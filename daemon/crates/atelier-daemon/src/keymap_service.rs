//! キーマップの読み出しと、キー1個の安全な書き込み（ipc.md §4.5・§4.6）。
//!
//! 上位仕様 6.3 の原則に沿う:
//! - 正は EEPROM。読むたびにキーボードから読み直し、デーモンはキーマップを持たない
//! - 解釈できないキーコードを壊さない。書くのは指定された1キーの2バイトだけ（`set_keycode`）で、
//!   バッファ書き込み（`0x13`）は使わない

use atelier_core::keycode::is_forbidden;
use atelier_core::keymap::{KeyPos, Keymap};
use atelier_hid::{HidError, via};
use atelier_ipc::message::{
    ErrorBody, ErrorCode, KeyDto, KeymapResult, LabelDto, LayoutDto, SetKeyParams, SetKeyResult,
};

use crate::keyboard::ConnectedKeyboard;

/// HID のエラーを IPC のエラーに。
pub fn device_error(e: HidError) -> ErrorBody {
    ErrorBody::new(ErrorCode::DeviceError, e.to_string())
}

/// 配列定義と全レイヤーのキーマップを読む。
pub fn read_keymap(kb: &mut ConnectedKeyboard) -> Result<KeymapResult, HidError> {
    let (layers, rows, cols) = (kb.layers, kb.definition.rows, kb.definition.cols);
    let bytes = via::read_keymap_buffer(kb.dev.as_mut(), Keymap::byte_len(layers, rows, cols))?;
    let keymap =
        Keymap::from_be_bytes(layers, rows, cols, &bytes).map_err(|e| HidError::Protocol(e.to_string()))?;

    // レイアウトオプションがある配列だけ問い合わせる（vial-gui `reload_keymap` と同じ）
    let choices = if kb.definition.labels.is_empty() {
        Vec::new()
    } else {
        let value = via::get_layout_options(kb.dev.as_mut())?;
        kb.definition.decode_layout_options(value)
    };

    let def = &kb.definition;
    Ok(KeymapResult {
        layers,
        rows,
        cols,
        keycode_version: kb.keycode_version().as_number(),
        layout: LayoutDto {
            keys: def
                .keys
                .iter()
                .map(|k| KeyDto {
                    row: k.row,
                    col: k.col,
                    x: k.x,
                    y: k.y,
                    w: k.w,
                    h: k.h,
                    r: k.r,
                    rx: k.rx,
                    ry: k.ry,
                    layout_index: k.layout_index,
                    layout_option: k.layout_option,
                })
                .collect(),
            labels: def
                .labels
                .iter()
                .map(|l| LabelDto {
                    name: l.name.clone(),
                    options: l.options.clone(),
                })
                .collect(),
            choices,
        },
        keymap: keymap.to_nested(),
    })
}

/// キー1個を書く。書く前に読み、書いた後に読み直して一致を確かめる。
///
/// 通信エラーは [`SetKeyError::Device`] で返す（呼び出し側がキーボードを切断扱いにするため）。
pub fn set_key_verified(kb: &mut ConnectedKeyboard, p: SetKeyParams) -> Result<SetKeyResult, SetKeyError> {
    // 1. 範囲
    let pos = KeyPos {
        layer: p.layer,
        row: p.row,
        col: p.col,
    };
    if pos.layer >= kb.layers || pos.row >= kb.definition.rows || pos.col >= kb.definition.cols {
        return Err(SetKeyError::Rejected(ErrorBody::new(
            ErrorCode::InvalidParams,
            format!(
                "範囲外です（layer={}, row={}, col={}。layers={}, rows={}, cols={}）",
                p.layer, p.row, p.col, kb.layers, kb.definition.rows, kb.definition.cols
            ),
        )));
    }
    if !kb.definition.has_key(p.row, p.col) {
        return Err(SetKeyError::Rejected(ErrorBody::new(
            ErrorCode::InvalidParams,
            format!("({}, {}) は配列図に無いキーです", p.row, p.col),
        )));
    }

    // 2. 禁止キーコード
    if is_forbidden(kb.keycode_version(), p.keycode) {
        return Err(SetKeyError::Rejected(ErrorBody::new(
            ErrorCode::ForbiddenKeycode,
            "QK_BOOT は書き込めません（必要なら Vial 公式アプリで unlock して書いてください）",
        )));
    }

    // 3. 書く前に読む
    let dev = kb.dev.as_mut();
    let before = via::get_keycode(dev, p.layer, p.row, p.col).map_err(SetKeyError::Device)?;
    if before != p.expected {
        return Err(SetKeyError::Rejected(ErrorBody::new(
            ErrorCode::Conflict,
            format!(
                "書く前に読んだ値 0x{before:04X} が expected 0x{:04X} と違います",
                p.expected
            ),
        )));
    }

    // 4. 既に同じなら書かない（EEPROM の書き換え回数を無駄に使わない）
    if before == p.keycode {
        return Ok(SetKeyResult {
            layer: p.layer,
            row: p.row,
            col: p.col,
            before,
            after: before,
            written: false,
        });
    }

    // 5. 書く
    via::set_keycode(dev, p.layer, p.row, p.col, p.keycode).map_err(SetKeyError::Device)?;

    // 6. 読み直して確かめる
    let after = via::get_keycode(dev, p.layer, p.row, p.col).map_err(SetKeyError::Device)?;
    if after != p.keycode {
        return Err(SetKeyError::Rejected(ErrorBody::new(
            ErrorCode::VerifyFailed,
            format!(
                "書いた後に読み直した値 0x{after:04X} が 0x{:04X} と一致しません",
                p.keycode
            ),
        )));
    }
    Ok(SetKeyResult {
        layer: p.layer,
        row: p.row,
        col: p.col,
        before,
        after,
        written: true,
    })
}

/// [`set_key_verified`] の失敗。
#[derive(Debug)]
pub enum SetKeyError {
    /// 要求を断った（何も書いていない、または読み直しで不一致）。
    Rejected(ErrorBody),
    /// 通信に失敗した。キーボードが抜けた可能性がある。
    Device(HidError),
}

impl SetKeyError {
    pub fn into_body(self) -> ErrorBody {
        match self {
            Self::Rejected(b) => b,
            Self::Device(e) => device_error(e),
        }
    }
}
