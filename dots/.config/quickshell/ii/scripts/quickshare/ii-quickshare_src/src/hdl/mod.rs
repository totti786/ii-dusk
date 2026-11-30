use std::collections::HashMap;

use p256::{PublicKey, SecretKey};
use serde::{Deserialize, Serialize};

use self::info::{InternalFileInfo, TransferMetadata};
use crate::securegcm::ukey2_client_init::CipherCommitment;
use crate::utils::RemoteDeviceInfo;

#[cfg(all(feature = "ble", target_os = "linux"))]
mod blea;
#[cfg(all(feature = "ble", target_os = "linux"))]
pub use blea::*;
pub(crate) mod frame_reader;
pub(crate) mod link;
mod inbound;
pub use inbound::*;
pub(crate) mod info;
mod mdns_discovery;
pub use mdns_discovery::*;
mod mdns;
pub use mdns::*;
mod outbound;
pub use outbound::*;

#[allow(dead_code)]
#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
pub enum State {
    #[default]
    Initial,
    ReceivedConnectionRequest,
    SentUkeyServerInit,
    SentUkeyClientInit,
    SentUkeyClientFinish,
    SentPairedKeyEncryption,
    ReceivedUkeyClientFinish,
    SentConnectionResponse,
    SentPairedKeyResult,
    SentIntroduction,
    ReceivedPairedKeyResult,
    WaitingForUserConsent,
    ReceivingFiles,
    SendingFiles,
    Disconnected,
    Rejected,
    Cancelled,
    Finished,
}

#[derive(Debug, Default)]
pub struct InnerState {
    pub id: String,
    pub server_seq: i32,
    pub client_seq: i32,
    pub encryption_done: bool,

    // Subject to be used-facing for progress, ...
    pub state: State,
    pub remote_device_info: Option<RemoteDeviceInfo>,
    pub pin_code: Option<String>,
    pub transfer_metadata: Option<TransferMetadata>,
    pub transferred_files: HashMap<i64, InternalFileInfo>,

    // Everything needed for encryption/decryption/verif
    pub cipher_commitment: Option<CipherCommitment>,
    pub private_key: Option<SecretKey>,
    pub public_key: Option<PublicKey>,
    pub server_init_data: Option<Vec<u8>>,
    pub client_init_msg_data: Option<Vec<u8>>,
    pub ukey_client_finish_msg_data: Option<Vec<u8>>,
    pub decrypt_key: Option<Vec<u8>>,
    pub recv_hmac_key: Option<Vec<u8>>,
    pub encrypt_key: Option<Vec<u8>>,
    pub send_hmac_key: Option<Vec<u8>>,

    // Used to handle/track ingress transfer
    pub text_payload: Option<TextPayloadInfo>,
    // pub text_payload_id: i64,
    // pub text_is_url: bool,
    // pub wifi_ssid: Option<String>,
    pub payload_buffers: HashMap<i64, Vec<u8>>,

    /// Files in the order they were offered.
    pub file_order: Vec<i64>,
    /// Why the transfer ended badly, if it did.
    pub error: Option<&'static str>,
    /// Both sides have switched to the encrypted channel and may send sharing frames.
    pub secured: bool,
    pub last_progress: Option<std::time::Instant>,
}

impl State {
    pub fn is_terminal(&self) -> bool {
        matches!(
            self,
            State::Finished | State::Rejected | State::Cancelled | State::Disconnected
        )
    }
}

/// Progress is reported at most this often, apart from the last byte.
const PROGRESS_INTERVAL: std::time::Duration = std::time::Duration::from_millis(100);

impl InnerState {
    /// Whether it is worth telling the front end how far the transfer has come.
    pub fn progress_due(&mut self) -> bool {
        let done = self
            .transfer_metadata
            .as_ref()
            .is_some_and(|m| m.ack_bytes >= m.total_bytes);
        let due = done
            || self
                .last_progress
                .is_none_or(|t| t.elapsed() >= PROGRESS_INTERVAL);
        if due {
            self.last_progress = Some(std::time::Instant::now());
        }
        due
    }
}

#[derive(Debug, Clone)]
pub enum TextPayloadInfo {
    Url(i64),
    Text(i64),
    Wifi((i64, String)),
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub enum TextPayloadType {
    Url,
    Text,
    Wifi,
}

impl TextPayloadInfo {
    fn get_i64_value(&self) -> i64 {
        match self {
            TextPayloadInfo::Url(value)
            | TextPayloadInfo::Text(value)
            | TextPayloadInfo::Wifi((value, _)) => value.to_owned(),
        }
    }
}
