//! VIA のコマンド（dynamic keymap ほか）。
//!
//! コマンド番号と引数の並びは vial-qmk `quantum/via.h` の `enum via_command_id` と
//! `quantum/via.c` の `raw_hid_receive` を根拠にしている。
//!
//! | ID | 名前 | 要求 | 応答 |
//! | --- | --- | --- | --- |
//! | `0x01` | get_protocol_version | `[01]` | `[01, ver_hi, ver_lo]` |
//! | `0x02` | get_keyboard_value | `[02, value_id]` | `layout_options` なら `[02, 02, b3, b2, b1, b0]`（BE） |
//! | `0x04` | dynamic_keymap_get_keycode | `[04, layer, row, col]` | `[04, layer, row, col, kc_hi, kc_lo]` |
//! | `0x05` | dynamic_keymap_set_keycode | `[05, layer, row, col, kc_hi, kc_lo]` | 同じバッファがそのまま返る |
//! | `0x11` | dynamic_keymap_get_layer_count | `[11]` | `[11, count]` |
//! | `0x12` | dynamic_keymap_get_buffer | `[12, off_hi, off_lo, size(<=28)]` | `[12, off_hi, off_lo, size, data...]` |
//!
//! ファームが知らないコマンドは先頭が `0xFF`（`id_unhandled`）になって返る。
//!
//! # set_keycode に Vial の unlock は要るか
//!
//! **要らない。** vial-qmk の `via.c` で unlock（`vial_unlocked`）を確かめているのは
//! `id_switch_matrix_state`・`id_dynamic_keymap_macro_set_buffer`・`id_bootloader_jump` だけで、
//! `id_dynamic_keymap_set_keycode` は無条件に `dynamic_keymap_set_keycode` を呼ぶ。
//! 例外は `QK_BOOT` の書き込みで、vial-gui は `QK_BOOT` を置くときだけ unlock を求める
//! （`protocol/keyboard_comm.py` の `set_key`）。また `set_buffer`（`0x13`）はファーム側で
//! unlock されていなければ `QK_BOOT` を `0xFFFF` に潰す（`nvm_dynamic_keymap.c`）。
//! 本アプリは `QK_BOOT` をそもそも書かない（`atelier_core::keycode::is_forbidden`）。
//!
//! なお unlock 中（`vial_unlock_in_progress`）はファームが Vial の一部コマンド以外を無視して
//! 受け取ったバッファをそのまま返すので、その間の set_keycode は効かない。書いた後の読み直しで検出する。

use crate::protocol::transact;
use crate::{HidError, RawHid};

pub const CMD_GET_PROTOCOL_VERSION: u8 = 0x01;
pub const CMD_GET_KEYBOARD_VALUE: u8 = 0x02;
pub const CMD_GET_KEYCODE: u8 = 0x04;
pub const CMD_SET_KEYCODE: u8 = 0x05;
pub const CMD_GET_LAYER_COUNT: u8 = 0x11;
pub const CMD_GET_BUFFER: u8 = 0x12;
pub const CMD_UNHANDLED: u8 = 0xFF;

/// `get_keyboard_value` の `id_layout_options`。
pub const VALUE_LAYOUT_OPTIONS: u8 = 0x02;

/// 1 回の `get_buffer` で読めるバイト数（vial-gui `BUFFER_FETCH_CHUNK`、ファームの `size <= 28`）。
pub const BUFFER_CHUNK: usize = 28;

fn check_echo(resp: &[u8], cmd: u8) -> Result<(), HidError> {
    if resp[0] == CMD_UNHANDLED && cmd != CMD_UNHANDLED {
        return Err(HidError::Protocol(format!(
            "コマンド 0x{cmd:02X} にファームが対応していません"
        )));
    }
    if resp[0] != cmd {
        return Err(HidError::Protocol(format!(
            "コマンド 0x{cmd:02X} の応答の先頭が 0x{:02X} でした",
            resp[0]
        )));
    }
    Ok(())
}

/// VIA プロトコルのバージョン（Vial ファームは 9）。
pub fn get_protocol_version(dev: &mut dyn RawHid) -> Result<u16, HidError> {
    let resp = transact(dev, &[CMD_GET_PROTOCOL_VERSION])?;
    check_echo(&resp, CMD_GET_PROTOCOL_VERSION)?;
    Ok(u16::from_be_bytes([resp[1], resp[2]]))
}

/// レイヤー数。
pub fn get_layer_count(dev: &mut dyn RawHid) -> Result<u8, HidError> {
    let resp = transact(dev, &[CMD_GET_LAYER_COUNT])?;
    check_echo(&resp, CMD_GET_LAYER_COUNT)?;
    Ok(resp[1])
}

/// レイアウトオプションの整数。
pub fn get_layout_options(dev: &mut dyn RawHid) -> Result<u32, HidError> {
    let resp = transact(dev, &[CMD_GET_KEYBOARD_VALUE, VALUE_LAYOUT_OPTIONS])?;
    check_echo(&resp, CMD_GET_KEYBOARD_VALUE)?;
    Ok(u32::from_be_bytes([resp[2], resp[3], resp[4], resp[5]]))
}

/// キー1個のキーコードを読む。
pub fn get_keycode(dev: &mut dyn RawHid, layer: u8, row: u8, col: u8) -> Result<u16, HidError> {
    let resp = transact(dev, &[CMD_GET_KEYCODE, layer, row, col])?;
    check_echo(&resp, CMD_GET_KEYCODE)?;
    if resp[1..4] != [layer, row, col] {
        return Err(HidError::Protocol(
            "get_keycode の応答の位置が要求と違います".into(),
        ));
    }
    Ok(u16::from_be_bytes([resp[4], resp[5]]))
}

/// キー1個のキーコードを書く（EEPROM に保存される）。
///
/// 直接呼ばず、前後で読み直す `atelier-daemon` の書き込み処理から使うこと。
pub fn set_keycode(dev: &mut dyn RawHid, layer: u8, row: u8, col: u8, keycode: u16) -> Result<(), HidError> {
    let [hi, lo] = keycode.to_be_bytes();
    let req = [CMD_SET_KEYCODE, layer, row, col, hi, lo];
    let resp = transact(dev, &req)?;
    check_echo(&resp, CMD_SET_KEYCODE)?;
    Ok(())
}

/// dynamic keymap のバッファを `offset` から `len` バイト読む（28 バイトずつ）。
pub fn read_keymap_buffer(dev: &mut dyn RawHid, len: usize) -> Result<Vec<u8>, HidError> {
    let mut out = Vec::with_capacity(len);
    let mut offset = 0usize;
    while offset < len {
        let size = BUFFER_CHUNK.min(len - offset);
        let off = u16::try_from(offset)
            .map_err(|_| HidError::Protocol("キーマップが 64KiB を超えています".into()))?;
        let [oh, ol] = off.to_be_bytes();
        let resp = transact(dev, &[CMD_GET_BUFFER, oh, ol, size as u8])?;
        check_echo(&resp, CMD_GET_BUFFER)?;
        if resp[1] != oh || resp[2] != ol || resp[3] as usize != size {
            return Err(HidError::Protocol(
                "get_buffer の応答の位置が要求と違います".into(),
            ));
        }
        out.extend_from_slice(&resp[4..4 + size]);
        offset += size;
    }
    Ok(out)
}
