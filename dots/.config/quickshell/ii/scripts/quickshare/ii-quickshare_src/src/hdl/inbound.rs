use std::os::unix::fs::FileExt;
use std::path::PathBuf;
use std::time::Duration;

use anyhow::anyhow;
use bytes::Bytes;
use p256::ecdh::diffie_hellman;
use p256::elliptic_curve::sec1::{FromEncodedPoint, ToEncodedPoint};
use p256::{EncodedPoint, PublicKey};
use prost::Message;
use rand::Rng;
use sha2::{Digest, Sha256, Sha512};
use tokio::io::AsyncWriteExt;
use tokio::net::tcp::OwnedWriteHalf;
use tokio::net::TcpStream;
use tokio::sync::broadcast::error::RecvError;
use tokio::sync::broadcast::{Receiver, Sender};
use tokio::sync::mpsc;

use super::frame_reader::{spawn_frame_reader, RawFrame};
use super::{link, InnerState, State};
use crate::channel::{ChannelAction, ChannelDirection, ChannelMessage};
use crate::errors::AppError;
use crate::hdl::info::{InternalFileInfo, TransferMetadata};
use crate::hdl::{TextPayloadInfo, TextPayloadType};
use crate::location_nearby_connections::payload_transfer_frame::{
    payload_header, PacketType, PayloadChunk, PayloadHeader,
};
use crate::location_nearby_connections::{KeepAliveFrame, OfflineFrame, PayloadTransferFrame};
use crate::securegcm::ukey2_alert::AlertType;
use crate::securegcm::{
    ukey2_message, Ukey2Alert, Ukey2ClientFinished, Ukey2ClientInit, Ukey2HandshakeCipher,
    Ukey2Message, Ukey2ServerInit,
};
use crate::securemessage::{EcP256PublicKey, GenericPublicKey, PublicKeyType, SecureMessage};
use crate::sharing_nearby::{paired_key_result_frame, text_metadata, wifi_credentials_metadata};
use crate::utils::{
    create_unique_file, decode_point, encode_point, gen_ecdsa_keypair, gen_random,
    get_download_dir, hkdf_extract_expand, parse_endpoint_info, to_four_digit_string, PartialFile,
    RemoteDeviceInfo,
};
use crate::{location_nearby_connections, sharing_nearby};

/// A peer that stops reading for this long ends the transfer.
const WRITE_TIMEOUT: Duration = Duration::from_secs(60);
/// How long a peer gets to read our goodbye and close.
const LINGER: Duration = Duration::from_secs(3);

#[derive(Debug)]
pub struct InboundRequest {
    writer: OwnedWriteHalf,
    frames: mpsc::Receiver<RawFrame>,
    pub state: InnerState,
    sender: Sender<ChannelMessage>,
    commands: Receiver<ChannelMessage>,
}

impl InboundRequest {
    pub fn new(
        socket: TcpStream,
        id: String,
        sender: Sender<ChannelMessage>,
        commands: Receiver<ChannelMessage>,
    ) -> Self {
        let (reader, writer) = socket.into_split();

        Self {
            writer,
            frames: spawn_frame_reader(reader),
            state: InnerState {
                id,
                server_seq: 0,
                client_seq: 0,
                state: State::Initial,
                encryption_done: false,
                ..Default::default()
            },
            sender,
            commands,
        }
    }

    /// How long the peer may stay silent in the current state.
    pub fn idle_limit(&self) -> Duration {
        match self.state.state {
            State::WaitingForUserConsent => Duration::from_secs(300),
            State::ReceivingFiles => Duration::from_secs(120),
            _ => Duration::from_secs(30),
        }
    }

    /// Handle one command from the user or one frame from the peer.
    pub async fn handle(&mut self) -> Result<(), anyhow::Error> {
        tokio::select! {
            biased;
            command = self.commands.recv() => {
                let command = match command {
                    Ok(c) => c,
                    Err(RecvError::Lagged(_)) => return Ok(()),
                    Err(RecvError::Closed) => return Err(anyhow!(AppError::NotAnError)),
                };
                if command.id != self.state.id {
                    return Ok(());
                }

                debug!("inbound: got: {:?}", command.action);
                let waiting = self.state.state == State::WaitingForUserConsent;
                match command.action {
                    Some(ChannelAction::AcceptTransfer) if waiting => {
                        self.accept_transfer().await?;
                    }
                    Some(ChannelAction::RejectTransfer) if waiting => {
                        self.update_state(|e| e.state = State::Rejected, true).await;
                        self.reject_transfer(Some(
                            sharing_nearby::connection_response_frame::Status::Reject,
                        ))
                        .await?;
                        self.linger().await;
                        return Err(anyhow!(AppError::NotAnError));
                    }
                    Some(ChannelAction::CancelTransfer) => return self.cancel().await,
                    _ => trace!("inbound: nothing to do"),
                }
            }
            frame = self.frames.recv() => {
                let Some(frame) = frame else {
                    return self.peer_gone().await;
                };
                self._handle(frame).await?
            }
        }

        Ok(())
    }

    pub async fn _handle(&mut self, frame_data: Vec<u8>) -> Result<(), anyhow::Error> {
        let current_state = &self.state;
        // Now determine what will be the request type based on current state
        match current_state.state {
            State::Initial => {
                debug!("Handling State::Initial frame");
                let frame = location_nearby_connections::OfflineFrame::decode(&*frame_data)?;
                let rdi = self.process_connection_request(&frame)?;
                info!("RemoteDeviceInfo: {:?}", &rdi);

                // Advance current state
                self.update_state(
                    |e: &mut InnerState| {
                        e.state = State::ReceivedConnectionRequest;
                        e.remote_device_info = Some(rdi);
                    },
                    false,
                )
                .await;
            }
            State::ReceivedConnectionRequest => {
                debug!("Handling State::ReceivedConnectionRequest frame");
                let msg = Ukey2Message::decode(&*frame_data)?;
                self.process_ukey2_client_init(&msg).await?;

                self.update_state(
                    |e: &mut InnerState| {
                        e.state = State::SentUkeyServerInit;
                        e.client_init_msg_data = Some(frame_data);
                    },
                    false,
                )
                .await;
            }
            State::SentUkeyServerInit => {
                debug!("Handling State::SentUkeyServerInit frame");
                let msg = Ukey2Message::decode(&*frame_data)?;
                self.process_ukey2_client_finish(&msg, &frame_data).await?;

                self.update_state(
                    |e: &mut InnerState| {
                        e.state = State::ReceivedUkeyClientFinish;
                    },
                    false,
                )
                .await;
            }
            State::ReceivedUkeyClientFinish => {
                debug!("Handling State::ReceivedUkeyClientFinish frame");
                let frame = location_nearby_connections::OfflineFrame::decode(&*frame_data)?;
                self.process_connection_response(&frame).await?;

                self.update_state(
                    |e: &mut InnerState| {
                        e.state = State::SentConnectionResponse;
                    },
                    false,
                )
                .await;
            }
            _ => {
                debug!("Handling SecureMessage frame");
                let smsg = SecureMessage::decode(&*frame_data)?;
                self.decrypt_and_process_secure_message(&smsg).await?;
            }
        }

        Ok(())
    }

    fn process_connection_request(
        &self,
        frame: &location_nearby_connections::OfflineFrame,
    ) -> Result<RemoteDeviceInfo, anyhow::Error> {
        let v1_frame = frame
            .v1
            .as_ref()
            .ok_or_else(|| anyhow!("Missing required fields"))?;

        if v1_frame.r#type() != location_nearby_connections::v1_frame::FrameType::ConnectionRequest
        {
            return Err(anyhow!(format!(
                "Unexpected frame type: {:?}",
                v1_frame.r#type()
            )));
        }

        let connection_request = v1_frame
            .connection_request
            .as_ref()
            .ok_or_else(|| anyhow!("Missing required fields"))?;

        let endpoint_info = connection_request
            .endpoint_info
            .as_ref()
            .ok_or_else(|| anyhow!("Missing endpoint info"))?;

        let (device_type, name) = parse_endpoint_info(endpoint_info)?;

        Ok(RemoteDeviceInfo {
            name: name.unwrap_or_default(),
            device_type,
        })
    }

    async fn process_ukey2_client_init(&mut self, msg: &Ukey2Message) -> Result<(), anyhow::Error> {
        if msg.message_type() != ukey2_message::Type::ClientInit {
            self.send_ukey2_alert(AlertType::BadMessageType).await?;
            return Err(anyhow!(
                "UKey2: message_type({:?}) != ClientInit",
                msg.message_type
            ));
        }

        let client_init = match Ukey2ClientInit::decode(msg.message_data()) {
            Ok(uk2ci) => uk2ci,
            Err(e) => {
                self.send_ukey2_alert(AlertType::BadMessageData).await?;
                return Err(anyhow!("UKey2: Ukey2ClientInit::decode: {}", e));
            }
        };

        if client_init.version() != 1 {
            self.send_ukey2_alert(AlertType::BadVersion).await?;
            return Err(anyhow!("UKey2: client_init.version != 1"));
        }

        if client_init.random().len() != 32 {
            self.send_ukey2_alert(AlertType::BadRandom).await?;
            return Err(anyhow!("UKey2: client_init.random.len != 32"));
        }

        // Searching for preferred cipher commitment
        let mut found = false;
        for commitment in &client_init.cipher_commitments {
            trace!("CipherCommitment: {:?}", commitment.handshake_cipher());
            if Ukey2HandshakeCipher::P256Sha512 == commitment.handshake_cipher() {
                found = true;
                self.update_state(
                    |e| {
                        e.cipher_commitment = Some(commitment.clone());
                    },
                    false,
                )
                .await;
                break;
            }
        }

        if !found {
            self.send_ukey2_alert(AlertType::BadHandshakeCipher).await?;
            return Err(anyhow!("UKey2: badHandshakeCipher"));
        }

        if client_init.next_protocol() != "AES_256_CBC-HMAC_SHA256" {
            self.send_ukey2_alert(AlertType::BadNextProtocol).await?;
            return Err(anyhow!(
                "UKey2: badNextProtocol: {}",
                client_init.next_protocol()
            ));
        }

        let (secret_key, public_key) = gen_ecdsa_keypair();

        let encoded_point = public_key.to_encoded_point(false);
        let x = encoded_point.x().unwrap();
        let y = encoded_point.y().unwrap();

        let pkey = GenericPublicKey {
            r#type: PublicKeyType::EcP256.into(),
            ec_p256_public_key: Some(EcP256PublicKey {
                x: encode_point(Bytes::from(x.to_vec()))?,
                y: encode_point(Bytes::from(y.to_vec()))?,
            }),
            ..Default::default()
        };

        let server_init = Ukey2ServerInit {
            version: Some(1),
            random: Some(rand::rng().random::<[u8; 32]>().to_vec()),
            handshake_cipher: Some(Ukey2HandshakeCipher::P256Sha512.into()),
            public_key: Some(pkey.encode_to_vec()),
        };

        let server_init_msg = Ukey2Message {
            message_type: Some(ukey2_message::Type::ServerInit.into()),
            message_data: Some(server_init.encode_to_vec()),
        };

        let server_init_data = server_init_msg.encode_to_vec();
        self.update_state(
            |e| {
                e.private_key = Some(secret_key);
                e.public_key = Some(public_key);
                e.server_init_data = Some(server_init_data.clone());
            },
            false,
        )
        .await;

        self.send_frame(server_init_data).await?;

        Ok(())
    }

    async fn process_ukey2_client_finish(
        &mut self,
        msg: &Ukey2Message,
        frame_data: &Vec<u8>,
    ) -> Result<(), anyhow::Error> {
        if msg.message_type() != ukey2_message::Type::ClientFinish {
            self.send_ukey2_alert(AlertType::BadMessageType).await?;
            return Err(anyhow!(
                "UKey2: message_type({:?}) != ClientFinish",
                msg.message_type
            ));
        }

        let sha512 = Sha512::digest(frame_data);
        if self.state.cipher_commitment.as_ref().unwrap().commitment() != &sha512[..] {
            error!("cipher_commitment isn't equals to sha512(frame_data)");
            return Err(anyhow!("UKey2: cipher_commitment != sha512"));
        }

        let client_finish = match Ukey2ClientFinished::decode(msg.message_data()) {
            Ok(uk2cf) => uk2cf,
            Err(e) => {
                return Err(anyhow!("UKey2: Ukey2ClientFinished::decode: {}", e));
            }
        };

        if client_finish.public_key.is_none() {
            return Err(anyhow!("UKey2: client_finish.public_key None"));
        }

        let client_public_key = match GenericPublicKey::decode(client_finish.public_key()) {
            Ok(cpk) => cpk,
            Err(e) => {
                return Err(anyhow!("UKey2: GenericPublicKey::decode: {}", e));
            }
        };

        self.finalize_key_exchange(client_public_key).await?;

        Ok(())
    }

    async fn process_connection_response(
        &mut self,
        frame: &location_nearby_connections::OfflineFrame,
    ) -> Result<(), anyhow::Error> {
        let v1_frame = frame
            .v1
            .as_ref()
            .ok_or_else(|| anyhow!("Missing required fields"))?;

        if v1_frame.r#type() != location_nearby_connections::v1_frame::FrameType::ConnectionResponse
        {
            return Err(anyhow!(format!(
                "Unexpected frame type: {:?}",
                v1_frame.r#type()
            )));
        }

        let response = location_nearby_connections::OfflineFrame {
			version: Some(location_nearby_connections::offline_frame::Version::V1.into()),
			v1: Some(location_nearby_connections::V1Frame {
				r#type: Some(location_nearby_connections::v1_frame::FrameType::ConnectionResponse.into()),
				connection_response: Some(location_nearby_connections::ConnectionResponseFrame {
					response: Some(location_nearby_connections::connection_response_frame::ResponseStatus::Accept.into()),
					os_info: Some(location_nearby_connections::OsInfo {
						r#type: Some(location_nearby_connections::os_info::OsType::Linux.into())
					}),
					..Default::default()
				}),
				..Default::default()
			})
		};

        self.send_frame(response.encode_to_vec()).await?;

        let paired_encryption = sharing_nearby::Frame {
            version: Some(sharing_nearby::frame::Version::V1.into()),
            v1: Some(sharing_nearby::V1Frame {
                r#type: Some(sharing_nearby::v1_frame::FrameType::PairedKeyEncryption.into()),
                paired_key_encryption: Some(sharing_nearby::PairedKeyEncryptionFrame {
                    secret_id_hash: Some(gen_random(6)),
                    signed_data: Some(gen_random(72)),
                    ..Default::default()
                }),
                ..Default::default()
            }),
        };

        self.send_encrypted_frame(&paired_encryption).await?;

        Ok(())
    }

    async fn decrypt_and_process_secure_message(
        &mut self,
        smsg: &SecureMessage,
    ) -> Result<(), anyhow::Error> {
        let d2d_msg = link::open(
            smsg,
            self.state.decrypt_key.as_ref(),
            self.state.recv_hmac_key.as_ref(),
        )?;

        let seq = self.get_client_seq_inc().await;
        if d2d_msg.sequence_number() != seq {
            return Err(anyhow!(
                "Error d2d_msg.sequence_number invalid ({} vs {})",
                d2d_msg.sequence_number(),
                seq
            ));
        }

        let offline = location_nearby_connections::OfflineFrame::decode(d2d_msg.message())?;
        let v1_frame = offline
            .v1
            .as_ref()
            .ok_or_else(|| anyhow!("Missing required fields"))?;
        match v1_frame.r#type() {
            location_nearby_connections::v1_frame::FrameType::PayloadTransfer => {
                trace!("Received FrameType::PayloadTransfer");
                let payload_transfer = v1_frame
                    .payload_transfer
                    .as_ref()
                    .ok_or_else(|| anyhow!("Missing required fields"))?;

                let header = payload_transfer
                    .payload_header
                    .as_ref()
                    .ok_or_else(|| anyhow!("Missing required fields"))?;
                let chunk = payload_transfer
                    .payload_chunk
                    .as_ref()
                    .ok_or_else(|| anyhow!("Missing required fields"))?;

                match header.r#type() {
                    payload_header::PayloadType::Bytes => {
                        debug!("Processing PayloadType::Bytes");
                        let payload_id = header.id();
                        let Some(buffer) = link::push_payload(
                            &mut self.state.payload_buffers,
                            payload_id,
                            header.total_size(),
                            chunk.offset(),
                            chunk.body.as_deref(),
                            (chunk.flags() & 1) == 1,
                        )?
                        else {
                            return Ok(());
                        };

                        let text_id = self.state.text_payload.as_ref().map(|t| t.get_i64_value());
                        if text_id == Some(payload_id) {
                            // The text is only taken once the user has said yes.
                            if self.state.state != State::ReceivingFiles {
                                warn!("Dropped text that arrived before it was accepted");
                                return Ok(());
                            }
                            return self.receive_text(&buffer).await;
                        }

                        let inner_frame = sharing_nearby::Frame::decode(buffer.as_slice())?;
                        self.process_transfer_setup(&inner_frame).await?;
                    }
                    payload_header::PayloadType::File => {
                        debug!("Processing PayloadType::File");
                        let payload_id = header.id();
                        if self.state.state != State::ReceivingFiles {
                            return Err(anyhow!("File data before the transfer was accepted"));
                        }

                        let file_internal = self
                            .state
                            .transferred_files
                            .get_mut(&payload_id)
                            .ok_or_else(|| {
                                anyhow!("File payload ID ({}) is not known", payload_id)
                            })?;

                        let current_offset = file_internal.bytes_transferred;
                        if chunk.offset() != current_offset {
                            return Err(anyhow!(
                                "Invalid offset into file {}, expected {}",
                                chunk.offset(),
                                current_offset
                            ));
                        }

                        let chunk_size = chunk.body().len();
                        if chunk_size as i64 > file_internal.total_size - current_offset {
                            return Err(anyhow!(
                                "Transferred file size exceeds previously specified value: {}",
                                file_internal.total_size
                            ));
                        }

                        if !chunk.body().is_empty() {
                            file_internal
                                .file
                                .as_ref()
                                .ok_or_else(|| anyhow!("File is not open"))?
                                .write_all_at(chunk.body(), current_offset as u64)
                                .map_err(|e| {
                                    error!("Could not write a received file: {e}");
                                    AppError::Failed("save_failed")
                                })?;
                            file_internal.bytes_transferred += chunk_size as i64;

                            if let Some(tmd) = self.state.transfer_metadata.as_mut() {
                                tmd.ack_bytes += chunk_size as u64;
                            }
                            if self.state.progress_due() {
                                self.inform().await;
                            }
                        }

                        if (chunk.flags() & 1) == 1 {
                            // Dropping `done` while it is short removes the file.
                            let Some(done) = self.state.transferred_files.remove(&payload_id) else {
                                return Ok(());
                            };
                            if done.bytes_transferred != done.total_size {
                                return Err(anyhow!(AppError::Failed("incomplete")));
                            }
                            if let Some(partial) = done.partial {
                                partial.keep();
                            }
                            if self.state.transferred_files.is_empty() {
                                info!("Transfer finished");
                                return self.finish().await;
                            }
                        }
                    }
                    payload_header::PayloadType::Stream => {
                        error!("Unhandled PayloadType::Stream: {:?}", header.r#type())
                    }
                    payload_header::PayloadType::UnknownPayloadType => {
                        error!(
                            "Invalid PayloadType::UnknownPayloadType: {:?}",
                            header.r#type()
                        )
                    }
                }
            }
            location_nearby_connections::v1_frame::FrameType::KeepAlive => {
                // Answer questions, not answers.
                if !v1_frame.keep_alive.as_ref().is_some_and(|k| k.ack()) {
                    trace!("Sending keepalive");
                    self.send_keepalive(true).await?;
                }
            }
            location_nearby_connections::v1_frame::FrameType::Disconnection => {
                return self.peer_gone().await;
            }
            _ => {
                warn!("Unhandled offline frame: {:?}", v1_frame.r#type());
            }
        }

        Ok(())
    }

    async fn process_transfer_setup(
        &mut self,
        frame: &sharing_nearby::Frame,
    ) -> Result<(), anyhow::Error> {
        let v1_frame = frame
            .v1
            .as_ref()
            .ok_or_else(|| anyhow!("Missing required fields"))?;

        if v1_frame.r#type() == sharing_nearby::v1_frame::FrameType::Cancel {
            info!("Transfer canceled");
            self.update_state(
                |e| {
                    e.state = State::Cancelled;
                    e.error = Some("peer_cancelled");
                },
                true,
            )
            .await;
            let _ = self.disconnection().await;
            self.linger().await;
            return Err(anyhow!(AppError::NotAnError));
        }

        match self.state.state {
            State::SentConnectionResponse => {
                debug!("Processing State::SentConnectionResponse");
                self.process_paired_key_encryption_frame(v1_frame).await?;
                self.update_state(
                    |e| {
                        e.state = State::SentPairedKeyResult;
                        e.secured = true;
                    },
                    false,
                )
                .await;
            }
            State::SentPairedKeyResult => {
                debug!("Processing State::SentPairedKeyResult");
                self.process_paired_key_result(v1_frame).await?;
                self.update_state(
                    |e| {
                        e.state = State::ReceivedPairedKeyResult;
                    },
                    false,
                )
                .await;
            }
            State::ReceivedPairedKeyResult => {
                debug!("Processing State::ReceivedPairedKeyResult");
                self.process_introduction(v1_frame).await?;
            }
            _ => {
                info!(
                    "Unhandled connection state in process_transfer_setup: {:?}",
                    self.state.state
                );
            }
        }

        Ok(())
    }

    async fn process_paired_key_encryption_frame(
        &mut self,
        v1_frame: &sharing_nearby::V1Frame,
    ) -> Result<(), anyhow::Error> {
        if v1_frame.paired_key_encryption.is_none() {
            return Err(anyhow!("Missing required fields"));
        }

        let paired_result = sharing_nearby::Frame {
            version: Some(sharing_nearby::frame::Version::V1.into()),
            v1: Some(sharing_nearby::V1Frame {
                r#type: Some(sharing_nearby::v1_frame::FrameType::PairedKeyResult.into()),
                paired_key_result: Some(sharing_nearby::PairedKeyResultFrame {
                    status: Some(paired_key_result_frame::Status::Unable.into()),
                }),
                ..Default::default()
            }),
        };

        self.send_encrypted_frame(&paired_result).await?;

        Ok(())
    }

    async fn process_paired_key_result(
        &self,
        v1_frame: &sharing_nearby::V1Frame,
    ) -> Result<(), anyhow::Error> {
        if v1_frame.paired_key_result.is_none() {
            return Err(anyhow!("Missing required fields"));
        }

        Ok(())
    }

    async fn process_introduction(
        &mut self,
        v1_frame: &sharing_nearby::V1Frame,
    ) -> Result<(), anyhow::Error> {
        let introduction = v1_frame
            .introduction
            .as_ref()
            .ok_or_else(|| anyhow!("Missing required fields"))?;

        // No need to inform the channel here, we'll do it anyway with files info
        self.update_state(
            |e| {
                e.state = State::WaitingForUserConsent;
            },
            false,
        )
        .await;

        if !introduction.file_metadata.is_empty() && introduction.text_metadata.is_empty() {
            trace!("process_introduction: handling file_metadata");
            let mut files_name = Vec::with_capacity(introduction.file_metadata.len());
            let mut total_bytes: u64 = 0;

            for file in &introduction.file_metadata {
                let safe_name = crate::utils::safe_file_name(file.name());
                let size = u64::try_from(file.size())
                    .map_err(|_| anyhow!("Negative file size"))?;
                total_bytes = total_bytes
                    .checked_add(size)
                    .ok_or_else(|| anyhow!("File sizes overflow"))?;

                // Nothing is created until the user accepts.
                let info = InternalFileInfo {
                    file_url: PathBuf::from(&safe_name),
                    bytes_transferred: 0,
                    total_size: file.size(),
                    file: None,
                    partial: None,
                };
                if self
                    .state
                    .transferred_files
                    .insert(file.payload_id(), info)
                    .is_some()
                {
                    return Err(anyhow!("Two files share a payload id"));
                }
                self.state.file_order.push(file.payload_id());
                files_name.push(safe_name);
            }

            let metadata = TransferMetadata {
                destination: Some(get_download_dir().to_string_lossy().into_owned()),
                files: Some(files_name),
                total_bytes,
                ..self.new_metadata()
            };

            self.ask_consent(metadata, None).await;
        } else if introduction.text_metadata.len() == 1 {
            trace!("process_introduction: handling text_metadata");
            let meta = introduction.text_metadata.first().unwrap();

            let (kind, payload) = match meta.r#type() {
                text_metadata::Type::Url => (
                    TextPayloadType::Url,
                    TextPayloadInfo::Url(meta.payload_id()),
                ),
                text_metadata::Type::PhoneNumber
                | text_metadata::Type::Address
                | text_metadata::Type::Text => (
                    TextPayloadType::Text,
                    TextPayloadInfo::Text(meta.payload_id()),
                ),
                text_metadata::Type::Unknown => return self.unsupported().await,
            };
            let metadata = TransferMetadata {
                text_type: Some(kind),
                text_description: meta.text_title.clone(),
                total_bytes: meta.size().max(0) as u64,
                ..self.new_metadata()
            };
            self.ask_consent(metadata, Some(payload)).await;
        } else if introduction.wifi_credentials_metadata.len() == 1 {
            trace!("process_introduction: handling wifi_credentials_metadata");
            let meta = introduction.wifi_credentials_metadata.first().unwrap();

            let security = match meta.security_type() {
                wifi_credentials_metadata::SecurityType::Open => "open",
                wifi_credentials_metadata::SecurityType::WpaPsk => "wpa",
                wifi_credentials_metadata::SecurityType::Wep => "wep",
                _ => "unknown",
            };
            let metadata = TransferMetadata {
                text_type: Some(TextPayloadType::Wifi),
                text_description: meta.ssid.clone(),
                wifi_security: Some(security.to_owned()),
                ..self.new_metadata()
            };
            let payload = TextPayloadInfo::Wifi((meta.payload_id(), meta.ssid().to_owned()));
            self.ask_consent(metadata, Some(payload)).await;
        } else {
            return self.unsupported().await;
        }

        Ok(())
    }

    fn new_metadata(&self) -> TransferMetadata {
        TransferMetadata {
            id: self.state.id.clone(),
            source: self.state.remote_device_info.clone(),
            pin_code: self.state.pin_code.clone(),
            ..Default::default()
        }
    }

    async fn ask_consent(&mut self, metadata: TransferMetadata, text: Option<TextPayloadInfo>) {
        info!("Asking for user consent: {}", self.state.id);
        self.update_state(
            |e| {
                e.text_payload = text;
                e.transfer_metadata = Some(metadata);
            },
            true,
        )
        .await;
    }

    /// Refuse something we cannot receive.
    async fn unsupported(&mut self) -> Result<(), anyhow::Error> {
        self.reject_transfer(Some(
            sharing_nearby::connection_response_frame::Status::UnsupportedAttachmentType,
        ))
        .await?;
        self.linger().await;
        Err(anyhow!(AppError::NotAnError))
    }

    async fn receive_text(&mut self, buffer: &[u8]) -> Result<(), anyhow::Error> {
        let info = self
            .state
            .text_payload
            .clone()
            .ok_or_else(|| anyhow!("No text was announced"))?;
        let (text, hidden) = match info {
            TextPayloadInfo::Url(_) | TextPayloadInfo::Text(_) => {
                (std::str::from_utf8(buffer)?.to_owned(), None)
            }
            // Wi-Fi details come as a message of their own, not as plain text.
            TextPayloadInfo::Wifi(_) => {
                let wifi = sharing_nearby::WifiCredentials::decode(buffer)?;
                (wifi.password().to_owned(), Some(wifi.hidden_ssid()))
            }
        };
        let received = buffer.len() as u64;
        if let Some(tmd) = self.state.transfer_metadata.as_mut() {
            tmd.text_payload = Some(text);
            tmd.wifi_hidden = hidden;
            tmd.ack_bytes = received;
        }
        info!("Transfer finished");
        self.finish().await
    }

    async fn finish(&mut self) -> Result<(), anyhow::Error> {
        self.update_state(|e| e.state = State::Finished, true).await;
        let _ = self.disconnection().await;
        self.linger().await;
        Err(anyhow!(AppError::NotAnError))
    }

    /// The peer hung up.
    async fn peer_gone(&mut self) -> Result<(), anyhow::Error> {
        if self.state.state.is_terminal() {
            return Err(anyhow!(AppError::NotAnError));
        }
        // Some senders never close an empty file. With nothing else outstanding,
        // everything has arrived.
        let files = &mut self.state.transferred_files;
        if self.state.state == State::ReceivingFiles
            && !files.is_empty()
            && files.values().all(|f| f.total_size == 0)
        {
            for partial in files.drain().filter_map(|(_, f)| f.partial) {
                partial.keep();
            }
            return self.finish().await;
        }
        Err(anyhow!(AppError::Failed("lost")))
    }

    /// Stop at the user's request.
    async fn cancel(&mut self) -> Result<(), anyhow::Error> {
        if self.state.state.is_terminal() {
            return Ok(());
        }
        self.update_state(|e| e.state = State::Cancelled, true).await;
        self.hang_up().await;
        Err(anyhow!(AppError::NotAnError))
    }

    /// The transfer broke: report why, and tell the peer if it can still hear us.
    pub async fn fail(&mut self, code: &'static str) {
        if self.state.state.is_terminal() {
            return;
        }
        // Unfinished files go now, before anybody is told it is over.
        self.state.transferred_files.clear();
        self.update_state(
            |e| {
                e.state = State::Disconnected;
                e.error = Some(code);
            },
            true,
        )
        .await;
        if !matches!(code, "lost" | "stalled") {
            self.hang_up().await;
        }
    }

    async fn hang_up(&mut self) {
        self.state.transferred_files.clear();
        let goodbye = async {
            if self.state.secured {
                let cancel = sharing_nearby::Frame {
                    version: Some(sharing_nearby::frame::Version::V1.into()),
                    v1: Some(sharing_nearby::V1Frame {
                        r#type: Some(sharing_nearby::v1_frame::FrameType::Cancel.into()),
                        ..Default::default()
                    }),
                };
                let _ = self.send_encrypted_frame(&cancel).await;
            }
            let _ = self.disconnection().await;
        };
        let _ = tokio::time::timeout(LINGER, goodbye).await;
        self.linger().await;
    }

    /// Close our side and read until the peer closes too. Closing with unread data
    /// would reset the connection and could lose what we just sent.
    async fn linger(&mut self) {
        let _ = self.writer.shutdown().await;
        let frames = &mut self.frames;
        let _ = tokio::time::timeout(LINGER, async { while frames.recv().await.is_some() {} }).await;
    }

    async fn disconnection(&mut self) -> Result<(), anyhow::Error> {
        let frame = location_nearby_connections::OfflineFrame {
            version: Some(location_nearby_connections::offline_frame::Version::V1.into()),
            v1: Some(location_nearby_connections::V1Frame {
                r#type: Some(
                    location_nearby_connections::v1_frame::FrameType::Disconnection.into(),
                ),
                disconnection: Some(location_nearby_connections::DisconnectionFrame {
                    ..Default::default()
                }),
                ..Default::default()
            }),
        };

        if self.state.encryption_done {
            self.encrypt_and_send(&frame).await
        } else {
            self.send_frame(frame.encode_to_vec()).await
        }
    }

    /// Create every offered file, each under a name nothing else has.
    fn create_files(&mut self) -> std::io::Result<()> {
        let dir = get_download_dir();
        std::fs::create_dir_all(&dir)?;
        let mut names = Vec::with_capacity(self.state.file_order.len());
        for id in &self.state.file_order {
            let Some(info) = self.state.transferred_files.get_mut(id) else {
                continue;
            };
            let (path, file) = create_unique_file(&dir, &info.file_url.to_string_lossy())?;
            info.partial = Some(PartialFile::new(path.clone()));
            info.file = Some(file);
            names.extend(path.file_name().map(|n| n.to_string_lossy().into_owned()));
            info.file_url = path;
        }
        if let (false, Some(tmd)) = (names.is_empty(), self.state.transfer_metadata.as_mut()) {
            tmd.files = Some(names);
        }
        Ok(())
    }

    async fn accept_transfer(&mut self) -> Result<(), anyhow::Error> {
        self.create_files().map_err(|e| {
            error!("Could not create the files: {e}");
            AppError::Failed("save_failed")
        })?;

        let frame = sharing_nearby::Frame {
            version: Some(sharing_nearby::frame::Version::V1.into()),
            v1: Some(sharing_nearby::V1Frame {
                r#type: Some(sharing_nearby::v1_frame::FrameType::Response.into()),
                connection_response: Some(sharing_nearby::ConnectionResponseFrame {
                    status: Some(sharing_nearby::connection_response_frame::Status::Accept.into()),
                }),
                ..Default::default()
            }),
        };

        self.send_encrypted_frame(&frame).await?;

        self.update_state(
            |e| {
                e.state = State::ReceivingFiles;
            },
            true,
        )
        .await;

        Ok(())
    }

    async fn reject_transfer(
        &mut self,
        reason: Option<sharing_nearby::connection_response_frame::Status>,
    ) -> Result<(), anyhow::Error> {
        let sreason = if let Some(r) = reason {
            r
        } else {
            sharing_nearby::connection_response_frame::Status::Reject
        };

        let frame = sharing_nearby::Frame {
            version: Some(sharing_nearby::frame::Version::V1.into()),
            v1: Some(sharing_nearby::V1Frame {
                r#type: Some(sharing_nearby::v1_frame::FrameType::Response.into()),
                connection_response: Some(sharing_nearby::ConnectionResponseFrame {
                    status: Some(sreason.into()),
                }),
                ..Default::default()
            }),
        };

        self.send_encrypted_frame(&frame).await?;

        Ok(())
    }

    async fn finalize_key_exchange(
        &mut self,
        raw_peer_key: GenericPublicKey,
    ) -> Result<(), anyhow::Error> {
        let peer_p256_key = raw_peer_key
            .ec_p256_public_key
            .ok_or_else(|| anyhow!("Missing required fields"))?;

        let mut bytes = vec![0x04];
        bytes.extend_from_slice(&decode_point(&peer_p256_key.x)?);
        bytes.extend_from_slice(&decode_point(&peer_p256_key.y)?);

        let encoded_point = EncodedPoint::from_bytes(bytes)?;
        let peer_key = Option::<PublicKey>::from(PublicKey::from_encoded_point(&encoded_point))
            .ok_or_else(|| anyhow!("The peer's key is not on the curve"))?;
        let priv_key = self.state.private_key.as_ref().unwrap();

        let dhs = diffie_hellman(priv_key.to_nonzero_scalar(), peer_key.as_affine());
        let derived_secret = Sha256::digest(dhs.raw_secret_bytes());

        let mut ukey_info: Vec<u8> = vec![];
        ukey_info.extend_from_slice(self.state.client_init_msg_data.as_ref().unwrap());
        ukey_info.extend_from_slice(self.state.server_init_data.as_ref().unwrap());

        let auth_label = "UKEY2 v1 auth".as_bytes();
        let next_label = "UKEY2 v1 next".as_bytes();

        let auth_string = hkdf_extract_expand(auth_label, &derived_secret, &ukey_info, 32)?;
        let next_secret = hkdf_extract_expand(next_label, &derived_secret, &ukey_info, 32)?;

        let salt_hex = "82AA55A0D397F88346CA1CEE8D3909B95F13FA7DEB1D4AB38376B8256DA85510";
        let salt =
            hex::decode(salt_hex).map_err(|e| anyhow!("Failed to decode salt_hex: {}", e))?;

        let d2d_client = hkdf_extract_expand(&salt, &next_secret, "client".as_bytes(), 32)?;
        let d2d_server = hkdf_extract_expand(&salt, &next_secret, "server".as_bytes(), 32)?;

        let key_salt_hex = "BF9D2A53C63616D75DB0A7165B91C1EF73E537F2427405FA23610A4BE657642E";
        let key_salt = hex::decode(key_salt_hex)
            .map_err(|e| anyhow!("Failed to decode key_salt_hex: {}", e))?;

        let client_key = hkdf_extract_expand(&key_salt, &d2d_client, "ENC:2".as_bytes(), 32)?;
        let client_hmac_key = hkdf_extract_expand(&key_salt, &d2d_client, "SIG:1".as_bytes(), 32)?;
        let server_key = hkdf_extract_expand(&key_salt, &d2d_server, "ENC:2".as_bytes(), 32)?;
        let server_hmac_key = hkdf_extract_expand(&key_salt, &d2d_server, "SIG:1".as_bytes(), 32)?;

        self.update_state(
            |e| {
                e.decrypt_key = Some(client_key);
                e.recv_hmac_key = Some(client_hmac_key);
                e.encrypt_key = Some(server_key);
                e.send_hmac_key = Some(server_hmac_key);
                e.pin_code = Some(to_four_digit_string(&auth_string));
                e.encryption_done = true;
            },
            false,
        )
        .await;

        debug!("Session keys agreed");

        Ok(())
    }

    async fn send_ukey2_alert(&mut self, atype: AlertType) -> Result<(), anyhow::Error> {
        let alert = Ukey2Alert {
            r#type: Some(atype.into()),
            error_message: None,
        };

        let data = Ukey2Message {
            message_type: Some(ukey2_message::Type::Alert.into()),
            message_data: Some(alert.encode_to_vec()),
        };

        self.send_frame(data.encode_to_vec()).await
    }

    async fn send_encrypted_frame(
        &mut self,
        frame: &sharing_nearby::Frame,
    ) -> Result<(), anyhow::Error> {
        let frame_data = frame.encode_to_vec();
        let body_size = frame_data.len();

        let payload_header = PayloadHeader {
            id: Some(rand::rng().random_range(i64::MIN..i64::MAX)),
            r#type: Some(payload_header::PayloadType::Bytes.into()),
            total_size: Some(body_size as i64),
            is_sensitive: Some(false),
            ..Default::default()
        };

        let transfer = PayloadTransferFrame {
            packet_type: Some(PacketType::Data.into()),
            payload_chunk: Some(PayloadChunk {
                offset: Some(0),
                flags: Some(0),
                body: Some(frame_data),
            }),
            payload_header: Some(payload_header.clone()),
            ..Default::default()
        };

        let wrapper = location_nearby_connections::OfflineFrame {
            version: Some(location_nearby_connections::offline_frame::Version::V1.into()),
            v1: Some(location_nearby_connections::V1Frame {
                r#type: Some(
                    location_nearby_connections::v1_frame::FrameType::PayloadTransfer.into(),
                ),
                payload_transfer: Some(transfer),
                ..Default::default()
            }),
        };

        // Encrypt and send offline
        self.encrypt_and_send(&wrapper).await?;

        // Send lastChunk
        let transfer = PayloadTransferFrame {
            packet_type: Some(PacketType::Data.into()),
            payload_chunk: Some(PayloadChunk {
                offset: Some(body_size as i64),
                flags: Some(1), // lastChunk
                body: Some(vec![]),
            }),
            payload_header: Some(payload_header),
            ..Default::default()
        };

        let wrapper = location_nearby_connections::OfflineFrame {
            version: Some(location_nearby_connections::offline_frame::Version::V1.into()),
            v1: Some(location_nearby_connections::V1Frame {
                r#type: Some(
                    location_nearby_connections::v1_frame::FrameType::PayloadTransfer.into(),
                ),
                payload_transfer: Some(transfer),
                ..Default::default()
            }),
        };

        // Encrypt and send offline
        self.encrypt_and_send(&wrapper).await?;

        Ok(())
    }

    async fn encrypt_and_send(&mut self, frame: &OfflineFrame) -> Result<(), anyhow::Error> {
        let seq = self.get_server_seq_inc().await;
        let data = link::seal(
            frame,
            seq,
            self.state.encrypt_key.as_ref(),
            self.state.send_hmac_key.as_ref(),
        )?;
        self.send_frame(data).await
    }

    async fn send_keepalive(&mut self, ack: bool) -> Result<(), anyhow::Error> {
        let ack_frame = location_nearby_connections::OfflineFrame {
            version: Some(location_nearby_connections::offline_frame::Version::V1.into()),
            v1: Some(location_nearby_connections::V1Frame {
                r#type: Some(location_nearby_connections::v1_frame::FrameType::KeepAlive.into()),
                keep_alive: Some(KeepAliveFrame { ack: Some(ack) }),
                ..Default::default()
            }),
        };

        if self.state.encryption_done {
            self.encrypt_and_send(&ack_frame).await
        } else {
            self.send_frame(ack_frame.encode_to_vec()).await
        }
    }

    async fn send_frame(&mut self, data: Vec<u8>) -> Result<(), anyhow::Error> {
        let frame = link::prefixed(&data);
        tokio::time::timeout(WRITE_TIMEOUT, self.writer.write_all(&frame))
            .await
            .map_err(|_| AppError::Failed("stalled"))??;
        Ok(())
    }

    async fn get_server_seq_inc(&mut self) -> i32 {
        self.update_state(
            |e| {
                e.server_seq += 1;
            },
            false,
        )
        .await;

        self.state.server_seq
    }

    async fn get_client_seq_inc(&mut self) -> i32 {
        self.update_state(
            |e| {
                e.client_seq += 1;
            },
            false,
        )
        .await;

        self.state.client_seq
    }

    async fn update_state<F>(&mut self, f: F, inform: bool)
    where
        F: FnOnce(&mut InnerState),
    {
        f(&mut self.state);

        if inform {
            self.inform().await;
        }
    }

    /// Tell the front end where the transfer stands. Nothing is said about a
    /// connection that never offered anything.
    async fn inform(&mut self) {
        if self.state.transfer_metadata.is_none() {
            return;
        }
        let _ = self.sender.send(ChannelMessage {
            id: self.state.id.clone(),
            direction: ChannelDirection::LibToFront,
            rtype: Some(crate::channel::TransferType::Inbound),
            state: Some(self.state.state.clone()),
            meta: self.state.transfer_metadata.clone(),
            error: self.state.error.map(String::from),
            ..Default::default()
        });
        tokio::task::yield_now().await;
    }
}
