use std::fs::{File, OpenOptions};
use std::net::Ipv4Addr;
use std::path::{Path, PathBuf};

use anyhow::anyhow;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine;
use bytes::Bytes;
use get_if_addrs::get_if_addrs;
use hkdf::Hkdf;
use num_bigint::{BigUint, ToBigInt};
use p256::elliptic_curve::rand_core::OsRng;
use p256::{PublicKey, SecretKey};
use rand::{Rng, RngCore};
use serde::{Deserialize, Serialize};
use sha2::Sha256;
use crate::{CUSTOM_DEVICE_NAME, CUSTOM_DOWNLOAD};

#[derive(Debug, Clone, Deserialize, PartialEq, Serialize)]
#[allow(dead_code)]
pub enum DeviceType {
    Unknown = 0,
    Phone = 1,
    Tablet = 2,
    Laptop = 3,
}

#[allow(dead_code)]
impl DeviceType {
    pub fn from_raw_value(value: u8) -> Self {
        match value {
            0 => DeviceType::Unknown,
            1 => DeviceType::Phone,
            2 => DeviceType::Tablet,
            3 => DeviceType::Laptop,
            _ => DeviceType::Unknown,
        }
    }
}

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct RemoteDeviceInfo {
    pub name: String,
    pub device_type: DeviceType,
}

impl RemoteDeviceInfo {
    pub fn serialize(&self) -> Vec<u8> {
        // 1 byte: Version(3 bits)|Visibility(1 bit)|Device Type(3 bits)|Reserved(1 bit)
        let mut endpoint_info: Vec<u8> = vec![(self.device_type.clone() as u8 & 0b111) << 1];

        // 16 bytes: unknown random bytes
        endpoint_info.extend((0..16).map(|_| rand::rng().random_range(0..=255)));

        // Device name in UTF-8 prefixed with 1-byte length
        let name = truncate_utf8(&self.name, MAX_DEVICE_NAME_LEN);
        endpoint_info.push(name.len() as u8);
        endpoint_info.extend(name.as_bytes());

        endpoint_info
    }
}

pub fn gen_mdns_name(endpoint_id: [u8; 4]) -> String {
    let mut name_b = Vec::new();

    let pcp: [u8; 1] = [0x23];
    name_b.extend_from_slice(&pcp);

    name_b.extend_from_slice(&endpoint_id);

    let service_id: [u8; 3] = [0xFC, 0x9F, 0x5E];
    name_b.extend_from_slice(&service_id);

    let unknown_bytes: [u8; 2] = [0x00, 0x00];
    name_b.extend_from_slice(&unknown_bytes);

    URL_SAFE_NO_PAD.encode(&name_b)
}

pub fn gen_mdns_endpoint_info(device_type: u8, device_name: &str) -> String {
    let mut record = Vec::new();

    // 1 byte: Version(3 bits)|Visibility(1 bit)|Device Type(3 bits)|Reserved(1 bits)
    // Device types: unknown=0, phone=1, tablet=2, laptop=3
    record.push(device_type << 1);

    let unknown_bytes = rand::rng().random::<[u8; 16]>();
    record.extend_from_slice(&unknown_bytes);

    let device_name = truncate_utf8(device_name, MAX_DEVICE_NAME_LEN).as_bytes();
    let length = device_name.len() as u8;
    record.push(length);
    record.extend_from_slice(device_name);

    URL_SAFE_NO_PAD.encode(&record)
}

/// Device type and, when it publishes one, name, from an endpoint info record:
/// one flag byte (version, hidden, device type), 16 identity bytes, then for a visible
/// device a length byte and the name. Some phones stop after the first 17 bytes.
pub fn parse_endpoint_info(bytes: &[u8]) -> Result<(DeviceType, Option<String>), anyhow::Error> {
    if bytes.len() < 17 {
        return Err(anyhow!("Endpoint info too short: {} bytes", bytes.len()));
    }
    let device_type = DeviceType::from_raw_value((bytes[0] >> 1) & 0x7);
    let hidden = bytes[0] & 0x10 != 0;
    let name = match bytes.get(17) {
        Some(&length) if !hidden => {
            let raw = bytes
                .get(18..18 + length as usize)
                .ok_or_else(|| anyhow!("Invalid name length"))?;
            Some(std::str::from_utf8(raw)?.to_owned()).filter(|n| !n.is_empty())
        }
        _ => None,
    };
    Ok((device_type, name))
}

pub fn parse_mdns_endpoint_info(
    encoded_str: &str,
) -> Result<(DeviceType, Option<String>), anyhow::Error> {
    parse_endpoint_info(&URL_SAFE_NO_PAD.decode(encoded_str)?)
}

/// A P-256 coordinate as 32 bytes. Peers send them as signed big-endian integers, so
/// there may be a leading zero byte, or fewer than 32 bytes.
pub fn decode_point(coordinate: &[u8]) -> Result<[u8; 32], anyhow::Error> {
    let start = coordinate
        .iter()
        .position(|&b| b != 0)
        .unwrap_or(coordinate.len());
    let digits = &coordinate[start..];
    if digits.len() > 32 {
        return Err(anyhow!("Key coordinate too long"));
    }
    let mut out = [0u8; 32];
    out[32 - digits.len()..].copy_from_slice(digits);
    Ok(out)
}

pub fn gen_ecdsa_keypair() -> (SecretKey, PublicKey) {
    let secret_key = SecretKey::random(&mut OsRng);
    let public_key = secret_key.public_key();

    (secret_key, public_key)
}

pub fn encode_point(unsigned: Bytes) -> Result<Vec<u8>, anyhow::Error> {
    let big_int = BigUint::from_bytes_be(&unsigned)
        .to_bigint()
        .ok_or_else(|| anyhow!("Failed to convert to bigint"))?;

    Ok(big_int.to_signed_bytes_be())
}

pub fn hkdf_extract_expand(
    salt: &[u8],
    input: &[u8],
    info: &[u8],
    output_len: usize,
) -> Result<Vec<u8>, anyhow::Error> {
    let hkdf = Hkdf::<Sha256>::new(Some(salt), input);
    let mut okm = vec![0u8; output_len];
    hkdf.expand(info, &mut okm)
        .map_err(|e| anyhow!("HKDF expand failed: {}", e))?;
    Ok(okm)
}

pub fn to_four_digit_string(bytes: &Vec<u8>) -> String {
    let k_hash_modulo = 9973;
    let k_hash_base_multiplier = 31;

    let mut hash = 0;
    let mut multiplier = 1;
    for &byte in bytes {
        let byte = byte as i8 as i32;
        hash = (hash + byte * multiplier) % k_hash_modulo;
        multiplier = (multiplier * k_hash_base_multiplier) % k_hash_modulo;
    }

    format!("{:04}", hash.abs())
}

pub fn gen_random(size: usize) -> Vec<u8> {
    let mut data = vec![0; size];
    rand::rng().fill_bytes(&mut data);

    data
}

pub fn get_download_dir() -> PathBuf {
    let cdown = CUSTOM_DOWNLOAD.read();
    match cdown {
        Ok(mg) => {
            if mg.is_some() {
                return mg.as_ref().unwrap().to_path_buf();
            }
        }
        Err(_) => {
            // TODO
        }
    }

    if let Some(user_dirs) = directories::UserDirs::new() {
        if let Some(dd) = user_dirs.download_dir() {
            return dd.to_path_buf();
        }

        return user_dirs.home_dir().to_path_buf();
    }

    Path::new("/").to_path_buf()
}

pub fn is_not_self_ip(ip_address: &Ipv4Addr) -> bool {
    if let Ok(if_addrs) = get_if_addrs() {
        for if_addr in if_addrs {
            if if_addr.ip() == *ip_address {
                return false;
            }
        }
    }

    true
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_gen_and_parse_mdns_info() {
        let device_name = "a_device_name";
        let device_type = DeviceType::Laptop;

        let info = gen_mdns_endpoint_info(device_type.clone() as u8, device_name);
        let parse_info = parse_mdns_endpoint_info(&info).unwrap();

        assert_eq!(parse_info.1.as_deref(), Some(device_name));
        assert_eq!(parse_info.0, device_type);
    }
}

pub fn hostname() -> Result<String, anyhow::Error> {
    let h = std::fs::read_to_string("/proc/sys/kernel/hostname")?;
    let h = h.trim();
    Ok(if h.is_empty() { "linux".into() } else { h.to_string() })
}

/// The longest device name: its length travels in one byte.
pub const MAX_DEVICE_NAME_LEN: usize = 255;
/// Longest file name accepted from a peer, leaving room for the number added to a
/// name that is taken (Linux allows 255 bytes).
const MAX_FILE_NAME_LEN: usize = 240;

/// `text` cut to at most `max` bytes without splitting a character.
pub fn truncate_utf8(text: &str, max: usize) -> &str {
    let mut end = text.len().min(max);
    while !text.is_char_boundary(end) {
        end -= 1;
    }
    &text[..end]
}

/// The name peers see: the one the user chose, otherwise the host name.
pub fn device_name() -> Result<String, anyhow::Error> {
    let chosen = CUSTOM_DEVICE_NAME
        .read()
        .ok()
        .and_then(|n| n.as_deref().map(str::trim).map(String::from))
        .filter(|n| !n.is_empty());
    let name = match chosen {
        Some(n) => n,
        None => hostname()?,
    };
    Ok(truncate_utf8(&name, MAX_DEVICE_NAME_LEN).to_owned())
}

/// Keep only the final path component of a name received from a peer, so a
/// hostile sender can't write outside the download directory.
pub fn safe_file_name(name: &str) -> String {
    let base = name.rsplit(['/', '\\']).next().unwrap_or("");
    let base: String = base
        .trim()
        .trim_start_matches('.')
        .chars()
        .filter(|c| !c.is_control())
        .collect();
    if base.is_empty() {
        return "file".into();
    }
    if base.len() <= MAX_FILE_NAME_LEN {
        return base;
    }
    // Too long: shorten the middle so the extension survives.
    match base.rfind('.').filter(|i| base.len() - i <= 16) {
        Some(i) => format!(
            "{}{}",
            truncate_utf8(&base[..i], MAX_FILE_NAME_LEN - (base.len() - i)),
            &base[i..]
        ),
        None => truncate_utf8(&base, MAX_FILE_NAME_LEN).to_owned(),
    }
}

/// Create `name` in `dir` without touching anything already there, trying
/// `name (1).ext`, `name (2).ext`, … until one is free. `create_new` checks and creates
/// in one step, so neither an existing file nor an earlier file of the same transfer is
/// ever truncated.
pub fn create_unique_file(dir: &Path, name: &str) -> std::io::Result<(PathBuf, File)> {
    let (stem, ext) = match name.rfind('.') {
        Some(i) if i > 0 => name.split_at(i),
        _ => (name, ""),
    };
    let mut candidate = dir.join(name);
    for counter in 1..10_000u32 {
        match OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&candidate)
        {
            Ok(file) => return Ok((candidate, file)),
            Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => {
                candidate = dir.join(format!("{stem} ({counter}){ext}"));
            }
            Err(e) => return Err(e),
        }
    }
    Err(std::io::Error::new(
        std::io::ErrorKind::AlreadyExists,
        "no free file name",
    ))
}

/// A file still being received: dropping this removes it, so a cancelled or broken
/// transfer leaves nothing that looks like a finished download.
#[derive(Debug)]
pub struct PartialFile(Option<PathBuf>);

impl PartialFile {
    pub fn new(path: PathBuf) -> Self {
        Self(Some(path))
    }

    /// Every byte arrived.
    pub fn keep(mut self) {
        self.0 = None;
    }
}

impl Drop for PartialFile {
    fn drop(&mut self) {
        if let Some(path) = self.0.take() {
            match std::fs::remove_file(&path) {
                Ok(()) => info!("Removed an unfinished file"),
                Err(e) => warn!("Could not remove an unfinished file {path:?}: {e}"),
            }
        }
    }
}

#[cfg(test)]
mod safe_name_tests {
    use super::*;

    #[test]
    fn strips_directories_and_dots() {
        assert_eq!(safe_file_name("../../etc/passwd"), "passwd");
        assert_eq!(safe_file_name("/abs/path/x.txt"), "x.txt");
        assert_eq!(safe_file_name("..\\..\\win.ini"), "win.ini");
        assert_eq!(safe_file_name(".bashrc"), "bashrc");
        assert_eq!(safe_file_name("photo 1.jpg"), "photo 1.jpg");
        assert_eq!(safe_file_name(".."), "file");
        assert_eq!(safe_file_name(""), "file");
        assert_eq!(safe_file_name("\u{1}\u{2}"), "file");
    }

    #[test]
    fn long_names_are_shortened_and_keep_their_extension() {
        let name = safe_file_name(&format!("{}.jpeg", "é".repeat(300)));
        assert!(name.len() <= MAX_FILE_NAME_LEN);
        assert!(name.ends_with("é.jpeg"));
        assert!(safe_file_name(&"a".repeat(600)).len() <= MAX_FILE_NAME_LEN);
    }

    fn scratch(tag: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("ii-qs-{tag}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn create_unique_file_never_overwrites() {
        let dir = scratch("unique");
        let (first, _) = create_unique_file(&dir, "same.txt").unwrap();
        std::fs::write(&first, b"keep me").unwrap();
        let (second, _) = create_unique_file(&dir, "same.txt").unwrap();
        let (third, _) = create_unique_file(&dir, "same.txt").unwrap();
        let (bare, _) = create_unique_file(&dir, "README").unwrap();
        let (bare2, _) = create_unique_file(&dir, "README").unwrap();

        assert_eq!(first.file_name().unwrap(), "same.txt");
        assert_eq!(second.file_name().unwrap(), "same (1).txt");
        assert_eq!(third.file_name().unwrap(), "same (2).txt");
        assert_eq!(bare.file_name().unwrap(), "README");
        assert_eq!(bare2.file_name().unwrap(), "README (1)");
        assert_eq!(std::fs::read(&first).unwrap(), b"keep me");
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn unfinished_files_are_removed_and_kept_ones_stay() {
        let dir = scratch("partial");
        let (half, _) = create_unique_file(&dir, "half").unwrap();
        let (whole, _) = create_unique_file(&dir, "whole").unwrap();
        drop(PartialFile::new(half.clone()));
        PartialFile::new(whole.clone()).keep();
        assert!(!half.exists());
        assert!(whole.exists());
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn endpoint_info_with_and_without_a_name() {
        let mut record = vec![1u8 << 1];
        record.extend([0u8; 16]);
        assert_eq!(parse_endpoint_info(&record).unwrap(), (DeviceType::Phone, None));
        assert!(parse_endpoint_info(&record[..16]).is_err());

        record.extend([2, b'h', b'i']);
        assert_eq!(
            parse_endpoint_info(&record).unwrap(),
            (DeviceType::Phone, Some("hi".into()))
        );
        record[17] = 9;
        assert!(parse_endpoint_info(&record).is_err());
        record[0] |= 0x10;
        assert_eq!(parse_endpoint_info(&record).unwrap(), (DeviceType::Phone, None));
    }

    #[test]
    fn short_and_signed_key_coordinates_are_padded() {
        let mut expected = [0u8; 32];
        expected[31] = 5;
        assert_eq!(decode_point(&[5]).unwrap(), expected);
        let mut signed = vec![0u8];
        signed.extend([0xffu8; 32]);
        assert_eq!(decode_point(&signed).unwrap(), [0xff; 32]);
        assert!(decode_point(&[1u8; 33]).is_err());
    }

    #[test]
    fn names_are_cut_between_characters() {
        let info = RemoteDeviceInfo {
            name: "é".repeat(200),
            device_type: DeviceType::Laptop,
        };
        let record = info.serialize();
        let (kind, name) = parse_endpoint_info(&record).unwrap();
        assert_eq!(kind, DeviceType::Laptop);
        assert_eq!(name.unwrap(), "é".repeat(127));
    }
}
