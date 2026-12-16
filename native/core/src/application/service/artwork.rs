//! Bounded cover images shared across the native players. Reject unsupported
//! containers and oversized decoded dimensions before any OS image decoder.
use super::{Error, Result};
use base64::{Engine, engine::general_purpose::STANDARD};
use serde::{Deserialize, Serialize};

const MAX_IMAGE: usize = 512 * 1024;
const MAX_DIMENSION: u32 = 4096;

#[derive(Deserialize, Serialize)]
pub struct Artwork {
    pub mime: String,
    pub width: u32,
    pub height: u32,
    pub data: String,
}

fn be_u16(bytes: &[u8]) -> Option<u32> {
    Some(u16::from_be_bytes(bytes.get(..2)?.try_into().ok()?) as u32)
}

fn be_u32(bytes: &[u8]) -> Option<u32> {
    Some(u32::from_be_bytes(bytes.get(..4)?.try_into().ok()?))
}

fn png(bytes: &[u8]) -> Option<(&'static str, u32, u32)> {
    if bytes.get(..16)? != b"\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR" {
        return None;
    }
    Some((
        "image/png",
        be_u32(bytes.get(16..)?)?,
        be_u32(bytes.get(20..)?)?,
    ))
}

fn jpeg(mut bytes: &[u8]) -> Option<(&'static str, u32, u32)> {
    bytes = bytes.strip_prefix(b"\xff\xd8")?;
    while bytes.first() == Some(&0xff) {
        bytes = &bytes[1..];
        if bytes.first() == Some(&0xff) {
            continue;
        }
        let marker = *bytes.first()?;
        if matches!(marker, 0xd9 | 0xda | 0x00) {
            return None;
        }
        let length = be_u16(bytes.get(1..)?)? as usize;
        if length < 2 {
            return None;
        }
        let segment = bytes.get(3..length + 1)?;
        if matches!(marker, 0xc0..=0xc3 | 0xc5..=0xc7 | 0xc9..=0xcb | 0xcd..=0xcf) {
            return Some((
                "image/jpeg",
                be_u16(segment.get(3..)?)?,
                be_u16(segment.get(1..)?)?,
            ));
        }
        bytes = &bytes[length + 1..];
    }
    None
}

pub(super) fn parse(data: String) -> Result<Artwork> {
    parse_bounded(data, MAX_IMAGE)
}

pub(super) fn parse_bounded(data: String, limit: usize) -> Result<Artwork> {
    if data.len() > limit.div_ceil(3) * 4 {
        return Err(Error::Limit);
    }
    let bytes = STANDARD.decode(&data).map_err(|_| Error::InvalidInput)?;
    if bytes.len() > limit {
        return Err(Error::Limit);
    }
    let (mime, width, height) = png(&bytes)
        .or_else(|| jpeg(&bytes))
        .ok_or(Error::InvalidInput)?;
    if !(1..=MAX_DIMENSION).contains(&width) || !(1..=MAX_DIMENSION).contains(&height) {
        return Err(Error::Limit);
    }
    Ok(Artwork {
        mime: mime.into(),
        width,
        height,
        data,
    })
}
