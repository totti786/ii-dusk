use std::collections::{HashMap, VecDeque};
use std::fs::File;
use std::io::Read;
use std::os::unix::fs::MetadataExt;
use std::path::Path;
use std::time::Duration;

use anyhow::anyhow;
use bytes::Bytes;
use p256::ecdh::diffie_hellman;
use p256::elliptic_curve::sec1::{FromEncodedPoint, ToEncodedPoint};
use p256::{EncodedPoint, PublicKey};
use prost::Message;
use rand::Rng;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256, Sha512};
use tokio::io::AsyncWriteExt;
use tokio::net::tcp::OwnedWriteHalf;
use tokio::net::TcpStream;
use tokio::sync::broadcast::error::RecvError;
use tokio::sync::broadcast::{Receiver, Sender};
use tokio::sync::mpsc;
use tokio::time::Instant;

use super::frame_reader::{spawn_frame_reader, RawFrame};
use super::info::{InternalFileInfo, TransferMetadata};
use super::{link, InnerState, State, TextPayloadInfo, TextPayloadType};
use crate::channel::{ChannelAction, ChannelDirection, ChannelMessage};
use crate::errors::AppError;
use crate::location_nearby_connections::bandwidth_upgrade_negotiation_frame::upgrade_path_info::Medium;
use crate::location_nearby_connections::connection_response_frame::ResponseStatus;
use crate::location_nearby_connections::payload_transfer_frame::{
    payload_header, PacketType, PayloadChunk, PayloadHeader,
};
use crate::location_nearby_connections::{KeepAliveFrame, OfflineFrame, PayloadTransferFrame};
use crate::securegcm::ukey2_alert::AlertType;
use crate::securegcm::ukey2_client_init::CipherCommitment;
use crate::securegcm::{
    ukey2_message, Ukey2Alert, Ukey2ClientFinished, Ukey2ClientInit, Ukey2HandshakeCipher,
    Ukey2Message, Ukey2ServerInit,
};
use crate::securemessage::{EcP256PublicKey, GenericPublicKey, PublicKeyType, SecureMessage};
use crate::sharing_nearby::{
    file_metadata, paired_key_result_frame, text_metadata, FileMetadata, IntroductionFrame,
    TextMetadata,
};
use crate::utils::{
    decode_point, device_name, encode_point, gen_ecdsa_keypair, gen_random, hkdf_extract_expand,
    to_four_digit_string, truncate_utf8, DeviceType, RemoteDeviceInfo,
};
use crate::{location_nearby_connections, sharing_nearby};

/// A peer that stops reading for this long ends the transfer.
const WRITE_TIMEOUT: Duration = Duration::from_secs(60);
/// How long the frame on its way gets to finish after the user cancels.
const CANCEL_GRACE: Duration = Duration::from_secs(3);
/// How long a peer gets to read our goodbye and close.
const LINGER: Duration = Duration::from_secs(3);
/// After the last byte the receiver hangs up first. Hanging up before it has saved
/// everything makes some receivers report a failure, so only do it after this long.
const HANG_UP_GRACE: Duration = Duration::from_secs(15);
const CHUNK_SIZE: i64 = 512 * 1024;

#[derive(Debug, Deserialize, Serialize)]
pub enum OutboundPayload {
    Files(Vec<String>),
    /// A link or a piece of text. `file` is where it came from, so that a send that
    /// failed can be tried again.
    Text {
        text: String,
        file: Option<String>,
    },
}

impl OutboundPayload {
    pub fn files(&self) -> Vec<String> {
        match self {
            Self::Files(files) => files.clone(),
            Self::Text { file, .. } => file.iter().cloned().collect(),
        }
    }

    fn text_type(&self) -> Option<TextPayloadType> {
        match self {
            Self::Files(_) => None,
            Self::Text { text, .. } if is_link(text) => Some(TextPayloadType::Url),
            Self::Text { .. } => Some(TextPayloadType::Text),
        }
    }

    /// Why this cannot be sent, found before the other device is bothered.
    pub fn check(&self) -> Result<(), &'static str> {
        match self {
            Self::Text { text, .. } if text.is_empty() => Err("no_files"),
            Self::Text { .. } => Ok(()),
            Self::Files(files) if files.is_empty() => Err("no_files"),
            Self::Files(files) => files.iter().try_for_each(|f| open_for_send(f).map(drop)),
        }
    }
}

/// A web address on its own, which the receiver can offer to open.
fn is_link(text: &str) -> bool {
    (text.starts_with("http://") || text.starts_with("https://"))
        && !text.chars().any(char::is_whitespace)
}

fn open_for_send(path: &str) -> Result<(File, u64), &'static str> {
    let meta = std::fs::metadata(path).map_err(|e| match e.kind() {
        std::io::ErrorKind::NotFound => "missing",
        _ => "unreadable",
    })?;
    if meta.is_dir() {
        return Err("directory");
    }
    // Anything else (a pipe, a socket) could block for ever on open.
    if !meta.is_file() {
        return Err("unreadable");
    }
    let file = File::open(path).map_err(|_| "unreadable")?;
    Ok((file, meta.size()))
}

/// The first line of a text, short enough for the receiver's prompt.
fn preview(text: &str) -> String {
    let line = text.trim().lines().next().unwrap_or("");
    let cut = truncate_utf8(line, 48);
    if cut.len() < line.len() {
        format!("{cut}…")
    } else {
        cut.to_owned()
    }
}

/// Resolves when the user cancels transfer `id`.
async fn cancel_requested(commands: &mut Receiver<ChannelMessage>, id: &str) {
    loop {
        match commands.recv().await {
            Ok(c) if c.id == id && c.action == Some(ChannelAction::CancelTransfer) => return,
            Ok(_) | Err(RecvError::Lagged(_)) => {}
            Err(RecvError::Closed) => std::future::pending().await,
        }
    }
}

#[derive(Debug)]
pub struct OutboundRequest {
    endpoint_id: [u8; 4],
    writer: OwnedWriteHalf,
    frames: mpsc::Receiver<RawFrame>,
    pub state: InnerState,
    sender: Sender<ChannelMessage>,
    commands: Receiver<ChannelMessage>,
    payload: OutboundPayload,
    /// Files still to be sent.
    queue: VecDeque<i64>,
    hang_up_at: Option<Instant>,
    /// The user cancelled while a frame was being written.
    cancel_pending: bool,
    /// A frame was left half written, so nothing more can be sent.
    writer_broken: bool,
}

impl OutboundRequest {
    pub fn new(
        endpoint_id: [u8; 4],
        socket: TcpStream,
        id: String,
        sender: Sender<ChannelMessage>,
        commands: Receiver<ChannelMessage>,
        payload: OutboundPayload,
        rdi: RemoteDeviceInfo,
    ) -> Self {
        let (reader, writer) = socket.into_split();
        let metadata = TransferMetadata {
            id: id.clone(),
            source: Some(rdi),
            files: Some(payload.files()),
            text_type: payload.text_type(),
            ..Default::default()
        };

        Self {
            endpoint_id,
            writer,
            frames: spawn_frame_reader(reader),
            state: InnerState {
                id,
                server_seq: 0,
                client_seq: 0,
                state: State::Initial,
                encryption_done: false,
                transfer_metadata: Some(metadata),
                ..Default::default()
            },
            sender,
            commands,
            payload,
            queue: VecDeque::new(),
            hang_up_at: None,
            cancel_pending: false,
            writer_broken: false,
        }
    }

    /// How long the peer may stay silent in the current state.
    pub fn idle_limit(&self) -> Duration {
        match self.state.state {
            State::SentIntroduction => Duration::from_secs(180),
            // Writing has its own timeout, and hanging up its own deadline.
            State::SendingFiles | State::Finished => Duration::from_secs(3600),
            _ => Duration::from_secs(30),
        }
    }

    /// Handle one command or one frame, or send the next piece of the payload.
    pub async fn handle(&mut self) -> Result<(), anyhow::Error> {
        let hang_up_at = self.hang_up_at;
        let sending = self.state.state == State::SendingFiles;

        // In this order: a cancel or a word from the peer always goes before more data.
        tokio::select! {
            biased;
            command = self.commands.recv() => {
                let command = match command {
                    Ok(c) => c,
                    Err(RecvError::Lagged(_)) => return Ok(()),
                    Err(RecvError::Closed) => return Err(anyhow!(AppError::NotAnError)),
                };
                if command.id == self.state.id
                    && command.action == Some(ChannelAction::CancelTransfer)
                {
                    return self.cancel().await;
                }
            }
            frame = self.frames.recv() => {
                let Some(frame) = frame else {
                    return Err(anyhow!(AppError::Failed("lost")));
                };
                self._handle(frame).await?
            }
            _ = tokio::time::sleep_until(hang_up_at.unwrap_or_else(Instant::now)),
                if hang_up_at.is_some() =>
            {
                let _ = self.disconnection().await;
                return Err(anyhow!(AppError::NotAnError));
            }
            _ = std::future::ready(()), if sending => {
                self.send_next_chunk().await?;
                if self.cancel_pending {
                    return self.cancel().await;
                }
            }
        }

        Ok(())
    }

    pub async fn _handle(&mut self, frame_data: Vec<u8>) -> Result<(), anyhow::Error> {
        let current_state = &self.state;
        // Now determine what will be the request type based on current state
        match current_state.state {
            State::SentUkeyClientInit => {
                debug!("Handling State::SentUkeyClientInit frame");
                let msg = Ukey2Message::decode(&*frame_data)?;
                self.update_state(
                    |e| {
                        e.server_init_data = Some(frame_data);
                    },
                    false,
                )
                .await;
                self.process_ukey2_server_init(&msg).await?;

                // Advance current state
                self.update_state(
                    |e: &mut InnerState| {
                        e.state = State::SentUkeyClientFinish;
                        e.encryption_done = true;
                    },
                    false,
                )
                .await;
            }
            State::SentUkeyClientFinish => {
                debug!("Handling State::SentUkeyClientFinish frame");
                let frame = location_nearby_connections::OfflineFrame::decode(&*frame_data)?;
                self.process_connection_response(&frame).await?;

                // The next frame is the receiver's paired key encryption.
                self.update_state(
                    |e: &mut InnerState| {
                        e.state = State::SentConnectionResponse;
                        e.server_init_data = Some(frame_data);
                        e.encryption_done = true;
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

    pub async fn send_connection_request(&mut self) -> Result<(), anyhow::Error> {
        let request = location_nearby_connections::OfflineFrame {
            version: Some(location_nearby_connections::offline_frame::Version::V1.into()),
            v1: Some(location_nearby_connections::V1Frame {
                r#type: Some(
                    location_nearby_connections::v1_frame::FrameType::ConnectionRequest.into(),
                ),
                connection_request: Some(location_nearby_connections::ConnectionRequestFrame {
                    endpoint_id: Some(String::from_utf8_lossy(&self.endpoint_id).to_string()),
                    endpoint_name: Some(device_name()?.into()),
                    endpoint_info: Some(
                        RemoteDeviceInfo {
                            name: device_name()?,
                            device_type: DeviceType::Laptop,
                        }
                        .serialize(),
                    ),
                    mediums: vec![Medium::WifiLan.into()],
                    ..Default::default()
                }),
                ..Default::default()
            }),
        };

        self.send_frame(request.encode_to_vec()).await?;

        Ok(())
    }

    pub async fn send_ukey2_client_init(&mut self) -> Result<(), anyhow::Error> {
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

        let finish_frame = Ukey2Message {
            message_type: Some(ukey2_message::Type::ClientFinish.into()),
            message_data: Some(
                Ukey2ClientFinished {
                    public_key: Some(pkey.encode_to_vec()),
                }
                .encode_to_vec(),
            ),
        };

        let sha512 = Sha512::digest(finish_frame.encode_to_vec());
        let frame = Ukey2Message {
            message_type: Some(ukey2_message::Type::ClientInit.into()),
            message_data: Some(
                Ukey2ClientInit {
                    version: Some(1),
                    random: Some(gen_random(32)),
                    next_protocol: Some(String::from("AES_256_CBC-HMAC_SHA256")),
                    cipher_commitments: vec![CipherCommitment {
                        handshake_cipher: Some(Ukey2HandshakeCipher::P256Sha512.into()),
                        commitment: Some(sha512.to_vec()),
                    }],
                }
                .encode_to_vec(),
            ),
        };

        self.send_frame(frame.encode_to_vec()).await?;

        self.update_state(
            |e| {
                e.state = State::SentUkeyClientInit;
                e.private_key = Some(secret_key);
                e.public_key = Some(public_key);
                e.client_init_msg_data = Some(frame.encode_to_vec());
                e.ukey_client_finish_msg_data = Some(finish_frame.encode_to_vec());
            },
            false,
        )
        .await;

        Ok(())
    }

    async fn process_ukey2_server_init(&mut self, msg: &Ukey2Message) -> Result<(), anyhow::Error> {
        if msg.message_type() != ukey2_message::Type::ServerInit {
            self.send_ukey2_alert(AlertType::BadMessageType).await?;
            return Err(anyhow!(
                "UKey2: message_type({:?}) != ServerInit",
                msg.message_type
            ));
        }

        let server_init = match Ukey2ServerInit::decode(msg.message_data()) {
            Ok(uk2si) => uk2si,
            Err(e) => {
                return Err(anyhow!("UKey2: Ukey2ClientFinished::decode: {}", e));
            }
        };

        if server_init.version() != 1 {
            self.send_ukey2_alert(AlertType::BadVersion).await?;
            return Err(anyhow!("UKey2: server_init.version != 1"));
        }

        if server_init.random().len() != 32 {
            self.send_ukey2_alert(AlertType::BadRandom).await?;
            return Err(anyhow!("UKey2: server_init.random.len != 32"));
        }

        if server_init.handshake_cipher() != Ukey2HandshakeCipher::P256Sha512 {
            self.send_ukey2_alert(AlertType::BadHandshakeCipher).await?;
            return Err(anyhow!("UKey2: handshake_cipher != P256Sha512"));
        }

        let server_public_key = match GenericPublicKey::decode(server_init.public_key()) {
            Ok(spk) => spk,
            Err(e) => {
                return Err(anyhow!("UKey2: GenericPublicKey::decode: {}", e));
            }
        };

        self.finalize_key_exchange(server_public_key).await?;
        self.send_frame(self.state.ukey_client_finish_msg_data.clone().unwrap())
            .await?;

        let frame = location_nearby_connections::OfflineFrame {
            version: Some(location_nearby_connections::offline_frame::Version::V1.into()),
            v1: Some(location_nearby_connections::V1Frame {
                r#type: Some(
                    location_nearby_connections::v1_frame::FrameType::ConnectionResponse.into(),
                ),
                connection_response: Some(location_nearby_connections::ConnectionResponseFrame {
					response: Some(location_nearby_connections::connection_response_frame::ResponseStatus::Accept.into()),
					os_info: Some(location_nearby_connections::OsInfo {
						r#type: Some(location_nearby_connections::os_info::OsType::Linux.into())
					}),
					..Default::default()
				}),
                ..Default::default()
            }),
        };

        self.send_frame(frame.encode_to_vec()).await?;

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

        let Some(response) = v1_frame.connection_response.as_ref() else {
            return Err(anyhow!("Unexpected None connection_response"));
        };

        if response.response() != ResponseStatus::Accept {
            self.update_state(|e| e.state = State::Rejected, true).await;
            return Err(anyhow!(AppError::NotAnError));
        }

        // Nothing encrypted goes out yet: the receiver switches its channel only after
        // sending this answer, so wait for its first encrypted frame.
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
                        let Some(buffer) = link::push_payload(
                            &mut self.state.payload_buffers,
                            header.id(),
                            header.total_size(),
                            chunk.offset(),
                            chunk.body.as_deref(),
                            (chunk.flags() & 1) == 1,
                        )?
                        else {
                            return Ok(());
                        };

                        let inner_frame = sharing_nearby::Frame::decode(buffer.as_slice())?;
                        self.process_transfer_setup(&inner_frame).await?;
                    }
                    payload_header::PayloadType::File => {
                        error!("Unhandled PayloadType::File: {:?}", header.r#type())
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
                return Err(anyhow!(if self.state.state.is_terminal() {
                    AppError::NotAnError
                } else {
                    AppError::Failed("lost")
                }));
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
                        e.state = State::SentIntroduction;
                    },
                    true,
                )
                .await;
            }
            State::SentIntroduction => {
                debug!("Processing State::SentIntroduction");
                self.process_consent(v1_frame).await?;
            }
            State::SendingFiles | State::Finished => {}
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
        &mut self,
        v1_frame: &sharing_nearby::V1Frame,
    ) -> Result<(), anyhow::Error> {
        if v1_frame.paired_key_result.is_none() {
            return Err(anyhow!("Missing required fields"));
        }

        let mut file_metadata: Vec<FileMetadata> = vec![];
        let mut text_metadata: Vec<TextMetadata> = vec![];
        let mut transferred_files: HashMap<i64, InternalFileInfo> = HashMap::new();
        let mut queue = VecDeque::new();
        let mut text_info = None;
        let mut total_to_send = 0u64;
        match &self.payload {
            OutboundPayload::Files(files) => {
                for f in files {
                    // One unreadable file fails the send: leaving it out would report
                    // success for less than was asked.
                    let (file, size) = open_for_send(f).map_err(AppError::Failed)?;
                    let path = Path::new(f);

                    let ftype = mime_guess::from_path(path)
                        .first_or_octet_stream()
                        .to_string();

                    let meta_type = if ftype.starts_with("image/") {
                        file_metadata::Type::Image
                    } else if ftype.starts_with("video/") {
                        file_metadata::Type::Video
                    } else if ftype.starts_with("audio/") {
                        file_metadata::Type::Audio
                    } else if path.extension().unwrap_or_default() == "apk" {
                        file_metadata::Type::App
                    } else {
                        file_metadata::Type::Unknown
                    };

                    debug!("File type to send: {}", ftype);
                    let fname = path
                        .file_name()
                        .ok_or(AppError::Failed("unreadable"))?;
                    let fmeta = FileMetadata {
                        // The attachment id, distinct from the payload id. Without it
                        // Google's receivers save the file and then report a failure.
                        id: Some(rand::rng().random::<i64>()),
                        payload_id: Some(rand::rng().random::<i64>()),
                        name: Some(fname.to_string_lossy().into_owned()),
                        size: Some(size as i64),
                        mime_type: Some(ftype),
                        r#type: Some(meta_type.into()),
                        ..Default::default()
                    };
                    queue.push_back(fmeta.payload_id());
                    transferred_files.insert(
                        fmeta.payload_id(),
                        InternalFileInfo {
                            file_url: path.to_path_buf(),
                            bytes_transferred: 0,
                            total_size: fmeta.size(),
                            file: Some(file),
                            partial: None,
                        },
                    );
                    file_metadata.push(fmeta);
                    total_to_send += size;
                }
            }
            OutboundPayload::Text { text, .. } => {
                let payload_id = rand::rng().random::<i64>();
                let (kind, info) = if is_link(text) {
                    (text_metadata::Type::Url, TextPayloadInfo::Url(payload_id))
                } else {
                    (text_metadata::Type::Text, TextPayloadInfo::Text(payload_id))
                };
                total_to_send = text.len() as u64;
                text_info = Some(info);
                text_metadata.push(TextMetadata {
                    id: Some(rand::rng().random::<i64>()),
                    payload_id: Some(payload_id),
                    text_title: Some(preview(text)),
                    r#type: Some(kind.into()),
                    size: Some(text.len() as i64),
                    ..Default::default()
                });
            }
        }

        self.queue = queue;
        self.update_state(
            |e| {
                if let Some(tmd) = e.transfer_metadata.as_mut() {
                    tmd.total_bytes = total_to_send;
                }
                e.transferred_files = transferred_files;
                e.text_payload = text_info;
            },
            false,
        )
        .await;

        let introduction = sharing_nearby::Frame {
            version: Some(sharing_nearby::frame::Version::V1.into()),
            v1: Some(sharing_nearby::V1Frame {
                r#type: Some(sharing_nearby::v1_frame::FrameType::Introduction.into()),
                introduction: Some(IntroductionFrame {
                    file_metadata,
                    text_metadata,
                    ..Default::default()
                }),
                ..Default::default()
            }),
        };

        self.send_encrypted_frame(&introduction).await?;

        Ok(())
    }

    async fn process_consent(
        &mut self,
        v1_frame: &sharing_nearby::V1Frame,
    ) -> Result<(), anyhow::Error> {
        if v1_frame.r#type() != sharing_nearby::v1_frame::FrameType::Response
            || v1_frame.connection_response.is_none()
        {
            return Err(anyhow!("Missing required fields"));
        }

        use sharing_nearby::connection_response_frame::Status;

        let status = v1_frame
            .connection_response
            .as_ref()
            .map(|r| r.status())
            .unwrap_or(Status::Unknown);
        match status {
            Status::Accept => {
                info!("State is now State::SendingFiles");
                self.update_state(|e| e.state = State::SendingFiles, true)
                    .await;
                self.send_text().await
            }
            Status::Reject => {
                self.update_state(|e| e.state = State::Rejected, true).await;
                let _ = self.disconnection().await;
                self.linger().await;
                Err(anyhow!(AppError::NotAnError))
            }
            other => {
                warn!("Consent not given: {other:?}");
                Err(anyhow!(AppError::Failed(match other {
                    Status::NotEnoughSpace => "no_space",
                    Status::UnsupportedAttachmentType => "unsupported",
                    Status::TimedOut => "timeout",
                    _ => "refused",
                })))
            }
        }
    }

    /// Text goes in one message; files are sent piece by piece by `send_next_chunk`.
    async fn send_text(&mut self) -> Result<(), anyhow::Error> {
        let Some(id) = self.state.text_payload.as_ref().map(|t| t.get_i64_value()) else {
            return Ok(());
        };
        let OutboundPayload::Text { text, .. } = &self.payload else {
            return Ok(());
        };
        let data = text.as_bytes().to_vec();
        let size = data.len() as u64;
        self.send_bytes(id, data).await?;
        if self.cancel_pending {
            return self.cancel().await;
        }
        if let Some(tmd) = self.state.transfer_metadata.as_mut() {
            tmd.ack_bytes = size;
        }
        self.finish_sending().await;
        Ok(())
    }

    async fn finish_sending(&mut self) {
        info!("All data has been transferred");
        self.hang_up_at = Some(Instant::now() + HANG_UP_GRACE);
        self.update_state(|e| e.state = State::Finished, true).await;
    }

    async fn send_next_chunk(&mut self) -> Result<(), anyhow::Error> {
        let Some(&current) = self.queue.front() else {
            self.finish_sending().await;
            return Ok(());
        };
        let info = self
            .state
            .transferred_files
            .get(&current)
            .ok_or_else(|| anyhow!("Unknown file in the queue"))?;
        let offset = info.bytes_transferred;
        let total = info.total_size;
        let file_name = info
            .file_url
            .file_name()
            .map(|name| name.to_string_lossy().into_owned());

        // Never more than was announced, and an early end is an error: the file has
        // changed since, and reading again would never get anywhere.
        let mut body = vec![0u8; (total - offset).min(CHUNK_SIZE) as usize];
        if !body.is_empty() {
            let read = info
                .file
                .as_ref()
                .ok_or_else(|| anyhow!("File is not open"))?
                .read(&mut body)
                .map_err(|e| {
                    error!("Could not read a file being sent: {e}");
                    AppError::Failed("unreadable")
                })?;
            if read == 0 {
                return Err(anyhow!(AppError::Failed("file_changed")));
            }
            body.truncate(read);
        }
        let sent = body.len() as i64;

        let payload_header = PayloadHeader {
            id: Some(current),
            r#type: Some(payload_header::PayloadType::File.into()),
            total_size: Some(total),
            is_sensitive: Some(false),
            file_name,
            ..Default::default()
        };

        if sent > 0 {
            self.send_chunk(payload_header.clone(), offset, 0, body)
                .await?;
            if self.cancel_pending {
                return Ok(());
            }
            if let Some(file) = self.state.transferred_files.get_mut(&current) {
                file.bytes_transferred += sent;
            }
            if let Some(tmd) = self.state.transfer_metadata.as_mut() {
                tmd.ack_bytes += sent as u64;
            }
            if self.state.progress_due() {
                self.inform().await;
            }
        }

        // The last bytes are out: close this file.
        if offset + sent == total {
            self.send_chunk(payload_header, total, 1, vec![]).await?;
            if self.cancel_pending {
                return Ok(());
            }
            self.state.transferred_files.remove(&current);
            self.queue.pop_front();
            if self.queue.is_empty() {
                self.finish_sending().await;
            }
        }

        Ok(())
    }

    async fn send_chunk(
        &mut self,
        header: PayloadHeader,
        offset: i64,
        flags: i32,
        body: Vec<u8>,
    ) -> Result<(), anyhow::Error> {
        let wrapper = location_nearby_connections::OfflineFrame {
            version: Some(location_nearby_connections::offline_frame::Version::V1.into()),
            v1: Some(location_nearby_connections::V1Frame {
                r#type: Some(
                    location_nearby_connections::v1_frame::FrameType::PayloadTransfer.into(),
                ),
                payload_transfer: Some(PayloadTransferFrame {
                    packet_type: Some(PacketType::Data.into()),
                    payload_chunk: Some(PayloadChunk {
                        offset: Some(offset),
                        flags: Some(flags),
                        body: Some(body),
                    }),
                    payload_header: Some(header),
                    ..Default::default()
                }),
                ..Default::default()
            }),
        };

        self.encrypt_and_send(&wrapper).await
    }

    /// Stop at the user's request.
    async fn cancel(&mut self) -> Result<(), anyhow::Error> {
        if self.state.state.is_terminal() {
            return Ok(());
        }
        self.cancel_pending = false;
        self.update_state(|e| e.state = State::Cancelled, true).await;
        self.hang_up().await;
        Err(anyhow!(AppError::NotAnError))
    }

    /// The transfer broke: report why, and tell the peer if it can still hear us.
    pub async fn fail(&mut self, code: &'static str) {
        if self.state.state.is_terminal() {
            return;
        }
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
        if self.writer_broken {
            return;
        }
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
                e.decrypt_key = Some(server_key);
                e.recv_hmac_key = Some(server_hmac_key);
                e.encrypt_key = Some(client_key);
                e.send_hmac_key = Some(client_hmac_key);
                e.pin_code = Some(to_four_digit_string(&auth_string));
                e.encryption_done = true;

                if let Some(ref mut tm) = e.transfer_metadata {
                    tm.pin_code = Some(to_four_digit_string(&auth_string));
                }
            },
            true,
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
        let id = rand::rng().random_range(i64::MIN..i64::MAX);
        self.send_bytes(id, frame.encode_to_vec()).await
    }

    /// A byte payload: the data, then the empty chunk that closes it.
    async fn send_bytes(&mut self, id: i64, data: Vec<u8>) -> Result<(), anyhow::Error> {
        let size = data.len() as i64;
        let header = PayloadHeader {
            id: Some(id),
            r#type: Some(payload_header::PayloadType::Bytes.into()),
            total_size: Some(size),
            is_sensitive: Some(false),
            ..Default::default()
        };
        self.send_chunk(header.clone(), 0, 0, data).await?;
        if self.cancel_pending {
            return Ok(());
        }
        self.send_chunk(header, size, 1, vec![]).await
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
        // While files are moving a write can wait a long time on a slow link, so a
        // cancel is listened for here too.
        let watching = self.state.state == State::SendingFiles && !self.cancel_pending;
        let writing = tokio::time::timeout(WRITE_TIMEOUT, self.writer.write_all(&frame));
        tokio::pin!(writing);
        let written = tokio::select! {
            biased;
            _ = cancel_requested(&mut self.commands, &self.state.id), if watching => {
                self.cancel_pending = true;
                // Let this frame finish, so that a cancel notice can still follow it.
                match tokio::time::timeout(CANCEL_GRACE, &mut writing).await {
                    Ok(Ok(Ok(()))) => {}
                    _ => self.writer_broken = true,
                }
                return Ok(());
            }
            written = &mut writing => written,
        };
        written.map_err(|_| AppError::Failed("stalled"))??;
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

    async fn inform(&mut self) {
        let _ = self.sender.send(ChannelMessage {
            id: self.state.id.clone(),
            direction: ChannelDirection::LibToFront,
            rtype: Some(crate::channel::TransferType::Outbound),
            state: Some(self.state.state.clone()),
            meta: self.state.transfer_metadata.clone(),
            error: self.state.error.map(String::from),
            ..Default::default()
        });
        tokio::task::yield_now().await;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn what_cannot_be_sent_is_found_first() {
        use std::os::unix::fs::PermissionsExt;
        let dir = std::env::temp_dir().join(format!("ii-qs-send-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let good = dir.join("good");
        let locked = dir.join("locked");
        std::fs::write(&good, b"x").unwrap();
        std::fs::write(&locked, b"x").unwrap();
        std::fs::set_permissions(&locked, std::fs::Permissions::from_mode(0)).unwrap();
        let check = |paths: &[&Path]| {
            OutboundPayload::Files(paths.iter().map(|p| p.display().to_string()).collect()).check()
        };

        assert_eq!(check(&[&good]), Ok(()));
        assert_eq!(check(&[]), Err("no_files"));
        assert_eq!(check(&[&good, &dir.join("absent")]), Err("missing"));
        assert_eq!(check(&[&dir]), Err("directory"));
        // Root reads anything, so this only means something for an ordinary user.
        if File::open(&locked).is_err() {
            assert_eq!(check(&[&good, &locked]), Err("unreadable"));
        }
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn only_a_bare_web_address_is_a_link() {
        assert!(is_link("https://example.org/a?b=1"));
        assert!(!is_link("see https://example.org"));
        assert!(!is_link("https://example.org and more"));
        assert!(!is_link("file:///etc/passwd"));
    }

    #[test]
    fn previews_are_one_short_line() {
        assert_eq!(preview("  hi\nthere"), "hi");
        assert_eq!(preview(&"é".repeat(40)), format!("{}…", "é".repeat(24)));
    }
}
