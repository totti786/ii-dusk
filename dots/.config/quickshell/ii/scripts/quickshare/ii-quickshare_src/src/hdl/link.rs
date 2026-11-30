//! The encrypted channel both directions share: sealing and opening secure messages,
//! writing frames, and the limits on what a peer may make us buffer.

use std::collections::HashMap;

use aes::Aes256;
use anyhow::anyhow;
use cbc::cipher::block_padding::Pkcs7;
use cbc::cipher::{BlockDecryptMut, BlockEncryptMut, KeyIvInit};
use hmac::{Hmac, Mac};
use prost::Message;
use sha2::Sha256;

use super::frame_reader::SANE_FRAME_LENGTH;
use crate::location_nearby_connections::OfflineFrame;
use crate::securegcm::{DeviceToDeviceMessage, GcmMetadata, Type};
use crate::securemessage::{EncScheme, Header, HeaderAndBody, SecureMessage, SigScheme};
use crate::utils::gen_random;

type HmacSha256 = Hmac<Sha256>;

/// Byte payloads (introduction, text) a peer may have unfinished at once.
const MAX_OPEN_PAYLOADS: usize = 8;

fn missing_key() -> anyhow::Error {
    anyhow!("no session key yet")
}

/// Encrypt and sign `frame` as message number `seq`.
pub fn seal(
    frame: &OfflineFrame,
    seq: i32,
    key: Option<&Vec<u8>>,
    hmac_key: Option<&Vec<u8>>,
) -> Result<Vec<u8>, anyhow::Error> {
    let key = key.ok_or_else(missing_key)?;
    let d2d_msg = DeviceToDeviceMessage {
        sequence_number: Some(seq),
        message: Some(frame.encode_to_vec()),
    };
    let iv = gen_random(16);
    let body = cbc::Encryptor::<Aes256>::new_from_slices(key, &iv)
        .map_err(|e| anyhow!("cipher: {e}"))?
        .encrypt_padded_vec_mut::<Pkcs7>(&d2d_msg.encode_to_vec());

    let header_and_body = HeaderAndBody {
        body,
        header: Header {
            encryption_scheme: EncScheme::Aes256Cbc.into(),
            signature_scheme: SigScheme::HmacSha256.into(),
            iv: Some(iv),
            public_metadata: Some(
                GcmMetadata {
                    r#type: Type::DeviceToDeviceMessage.into(),
                    version: Some(1),
                }
                .encode_to_vec(),
            ),
            ..Default::default()
        },
    }
    .encode_to_vec();

    let mut hmac = HmacSha256::new_from_slice(hmac_key.ok_or_else(missing_key)?)?;
    hmac.update(&header_and_body);

    Ok(SecureMessage {
        signature: hmac.finalize().into_bytes().to_vec(),
        header_and_body,
    }
    .encode_to_vec())
}

/// Check the signature of `smsg` and decrypt it.
pub fn open(
    smsg: &SecureMessage,
    key: Option<&Vec<u8>>,
    hmac_key: Option<&Vec<u8>>,
) -> Result<DeviceToDeviceMessage, anyhow::Error> {
    let mut hmac = HmacSha256::new_from_slice(hmac_key.ok_or_else(missing_key)?)?;
    hmac.update(&smsg.header_and_body);
    // Constant-time comparison.
    hmac.verify_slice(&smsg.signature)
        .map_err(|_| anyhow!("hmac!=signature"))?;

    let header_and_body = HeaderAndBody::decode(&*smsg.header_and_body)?;
    let decrypted = cbc::Decryptor::<Aes256>::new_from_slices(
        key.ok_or_else(missing_key)?,
        header_and_body.header.iv(),
    )
    .map_err(|e| anyhow!("cipher: {e}"))?
    .decrypt_padded_vec_mut::<Pkcs7>(&header_and_body.body)
    .map_err(|e| anyhow!("decrypt: {e}"))?;

    Ok(DeviceToDeviceMessage::decode(&*decrypted)?)
}

/// A frame with its big-endian length in front, as it goes on the wire.
pub fn prefixed(data: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(data.len() + 4);
    out.extend_from_slice(&(data.len() as u32).to_be_bytes());
    out.extend_from_slice(data);
    out
}

/// Add one chunk to a byte payload; returns the whole payload once `last` is set.
///
/// A payload may not grow past the size it declared, all unfinished ones together may
/// not pass the frame limit, and only a few can be open at once.
pub fn push_payload(
    buffers: &mut HashMap<i64, Vec<u8>>,
    id: i64,
    total_size: i64,
    offset: i64,
    body: Option<&[u8]>,
    last: bool,
) -> Result<Option<Vec<u8>>, anyhow::Error> {
    if !(0..=SANE_FRAME_LENGTH as i64).contains(&total_size) {
        return Err(anyhow!("Payload size out of range: {total_size}"));
    }
    if !buffers.contains_key(&id) && buffers.len() >= MAX_OPEN_PAYLOADS {
        return Err(anyhow!("Too many unfinished payloads"));
    }
    let others: usize = buffers
        .iter()
        .filter(|(k, _)| **k != id)
        .map(|(_, v)| v.len())
        .sum();
    let buffer = buffers.entry(id).or_default();
    if offset != buffer.len() as i64 {
        return Err(anyhow!(
            "Unexpected chunk offset: {offset}, expected: {}",
            buffer.len()
        ));
    }
    if let Some(body) = body {
        let len = buffer.len() + body.len();
        if len > total_size as usize || others + len > SANE_FRAME_LENGTH {
            return Err(anyhow!("Payload larger than allowed"));
        }
        buffer.extend_from_slice(body);
    }
    Ok(if last { buffers.remove(&id) } else { None })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn seal_then_open_round_trips_and_rejects_tampering() {
        let (key, mac) = (vec![7u8; 32], vec![9u8; 32]);
        let frame = OfflineFrame::default();
        let sealed = seal(&frame, 3, Some(&key), Some(&mac)).unwrap();
        let mut smsg = SecureMessage::decode(&*sealed).unwrap();
        let opened = open(&smsg, Some(&key), Some(&mac)).unwrap();
        assert_eq!(opened.sequence_number(), 3);
        assert_eq!(opened.message(), frame.encode_to_vec());
        smsg.signature[0] ^= 1;
        assert!(open(&smsg, Some(&key), Some(&mac)).is_err());
        assert!(open(&smsg, None, Some(&mac)).is_err());
    }

    #[test]
    fn payloads_are_bounded() {
        let mut b = HashMap::new();
        assert!(push_payload(&mut b, 1, -1, 0, None, false).is_err());
        assert!(push_payload(&mut b, 1, i64::MAX, 0, None, false).is_err());
        assert!(push_payload(&mut b, 1, 2, 0, Some(b"abc"), false).is_err());
        b.clear();
        for id in 0..MAX_OPEN_PAYLOADS as i64 {
            push_payload(&mut b, id, 4, 0, Some(b"a"), false).unwrap();
        }
        assert!(push_payload(&mut b, 99, 4, 0, Some(b"a"), false).is_err());
        assert_eq!(
            push_payload(&mut b, 0, 4, 1, Some(b"bc"), true).unwrap(),
            Some(b"abc".to_vec())
        );
        assert!(!b.contains_key(&0));
    }
}
