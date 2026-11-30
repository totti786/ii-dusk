use std::fs::File;
use std::path::PathBuf;

use serde::{Deserialize, Serialize};

use super::TextPayloadType;
use crate::utils::{PartialFile, RemoteDeviceInfo};

#[derive(Debug)]
pub struct InternalFileInfo {
    /// Outbound: the file being read. Inbound: the offered name until the user accepts,
    /// then the path actually created.
    pub file_url: PathBuf,
    pub bytes_transferred: i64,
    pub total_size: i64,
    pub file: Option<File>,
    /// Inbound only: removes the file again unless every byte of it arrived.
    pub partial: Option<PartialFile>,
}

#[derive(Debug, Clone, Default, Deserialize, Serialize)]
pub struct TransferMetadata {
    pub id: String,
    pub source: Option<RemoteDeviceInfo>,
    pub pin_code: Option<String>,

    pub destination: Option<String>,
    pub files: Option<Vec<String>>,

    pub text_type: Option<TextPayloadType>,
    pub text_description: Option<String>,
    /// The text, link or Wi-Fi password itself; only set once the user has accepted.
    pub text_payload: Option<String>,
    /// Wi-Fi only: "open", "wpa", "wep" or "unknown".
    pub wifi_security: Option<String>,
    pub wifi_hidden: Option<bool>,

    pub total_bytes: u64,
    pub ack_bytes: u64,
}
