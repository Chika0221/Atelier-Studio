//! Vial 固有のコマンド（先頭 `0xFE`）。
//!
//! 根拠は vial-qmk `quantum/vial.h`（`enum { vial_get_keyboard_id = 0x00, ... }`）と
//! `quantum/vial.c` の `vial_handle_cmd`、vial-gui `protocol/keyboard_comm.py` の `reload_layout`。
//!
//! | 要求 | 応答 |
//! | --- | --- |
//! | `[FE, 00]` get_keyboard_id | `[proto: u32 LE][uid: u64 LE]`（バッファ全体を上書き） |
//! | `[FE, 01]` get_size | `[size: u32 LE]` = 圧縮済み定義のバイト数 |
//! | `[FE, 02, page_lo, page_hi]` get_def | 定義の `page * 32` バイト目から 32 バイト |
//!
//! 定義（vial.json）はビルド時に `lzma.compress` で圧縮されている
//! （vial-qmk `util/vial_generate_definition.py`）。Python の `lzma.compress` の既定は
//! **xz 形式**なので xz として展開し、念のため古い `.lzma` 形式も試す。
//!
//! Vial の応答は要求を上書きして返すので（エコーしない）、VIA のような先頭バイトの照合はできない。

use std::io::Cursor;

use crate::protocol::transact;
use crate::{HidError, REPORT_LEN, RawHid};

pub const CMD_PREFIX: u8 = 0xFE;
pub const CMD_GET_KEYBOARD_ID: u8 = 0x00;
pub const CMD_GET_SIZE: u8 = 0x01;
pub const CMD_GET_DEFINITION: u8 = 0x02;

/// 定義のサイズの上限（壊れた応答で巨大な確保をしないため）。実際の vial.json の圧縮後は数 KB。
pub const MAX_DEFINITION_SIZE: u32 = 1024 * 1024;

/// `get_keyboard_id` の応答。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct KeyboardId {
    pub vial_protocol: u32,
    pub uid: u64,
}

pub fn get_keyboard_id(dev: &mut dyn RawHid) -> Result<KeyboardId, HidError> {
    let resp = transact(dev, &[CMD_PREFIX, CMD_GET_KEYBOARD_ID])?;
    let vial_protocol = u32::from_le_bytes(resp[0..4].try_into().unwrap());
    let uid = u64::from_le_bytes(resp[4..12].try_into().unwrap());
    // Vial に対応しないファーム（素の VIA）は 0xFE を知らず、先頭 0xFF・残りは要求のまま返す。
    if resp[0] == 0xFF && resp[1] == CMD_GET_KEYBOARD_ID {
        return Err(HidError::Protocol(
            "Vial に対応していないファームです（VIA のみ？）".into(),
        ));
    }
    Ok(KeyboardId { vial_protocol, uid })
}

/// 圧縮済みの定義を読み、展開した vial.json の文字列を返す。
pub fn get_definition(dev: &mut dyn RawHid) -> Result<String, HidError> {
    let resp = transact(dev, &[CMD_PREFIX, CMD_GET_SIZE])?;
    let size = u32::from_le_bytes(resp[0..4].try_into().unwrap());
    if size == 0 || size > MAX_DEFINITION_SIZE {
        return Err(HidError::Protocol(format!("定義のサイズが不正です: {size}")));
    }

    let mut compressed = Vec::with_capacity(size as usize);
    let pages = (size as usize).div_ceil(REPORT_LEN);
    for page in 0..pages {
        let page = u16::try_from(page).map_err(|_| HidError::Protocol("定義が大きすぎます".into()))?;
        let [lo, hi] = page.to_le_bytes();
        let resp = transact(dev, &[CMD_PREFIX, CMD_GET_DEFINITION, lo, hi])?;
        let remaining = size as usize - compressed.len();
        compressed.extend_from_slice(&resp[..remaining.min(REPORT_LEN)]);
    }

    let json = decompress(&compressed)?;
    String::from_utf8(json).map_err(|_| HidError::Protocol("定義が UTF-8 ではありません".into()))
}

/// xz（だめなら lzma）として展開する。
pub fn decompress(data: &[u8]) -> Result<Vec<u8>, HidError> {
    let mut out = Vec::new();
    if lzma_rs::xz_decompress(&mut Cursor::new(data), &mut out).is_ok() {
        return Ok(out);
    }
    out.clear();
    lzma_rs::lzma_decompress(&mut Cursor::new(data), &mut out)
        .map_err(|e| HidError::Protocol(format!("定義を展開できません: {e}")))?;
    Ok(out)
}
