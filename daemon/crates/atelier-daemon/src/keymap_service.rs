//! キーマップの読み出しと、安全な書き込み（ipc.md §4.5・§4.6・§4.7）。
//!
//! 上位仕様 6.3 の原則に沿う:
//! - 正は EEPROM。読むたびにキーボードから読み直し、デーモンはキーマップを持たない
//! - 解釈できないキーコードを壊さない。書くのは指定された1キーの2バイトだけ（`set_keycode`）で、
//!   バッファ書き込み（`0x13`）は使わない

use atelier_core::keycode::is_forbidden;
use atelier_core::keymap::{KeyPos, Keymap};
use atelier_hid::{HidError, via};
use sha2::{Digest, Sha256};
use std::collections::HashSet;

use atelier_ipc::message::{
    ApplyConflictData, ApplyParams, ApplyPartialData, ApplyResult, ErrorBody, ErrorCode, KeyConflict, KeyDto,
    KeyLocation, KeymapResult, KeymapState, LabelDto, LayoutDto, SetKeyParams, SetKeyResult,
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
        revision: Some(revision_of(&keymap.to_nested())),
        keymap: keymap.to_nested(),
    })
}

/// キーマップ全体のハッシュ（先頭 16 桁の hex）。CLI の `revision`（上位仕様 7.7.4）。
///
/// レイヤー数・行数・列数と全キーコードを順に流し込んだ SHA-256。1キーでも変われば変わる。
pub fn revision_of(keymap: &[Vec<Vec<u16>>]) -> String {
    let mut h = Sha256::new();
    h.update((keymap.len() as u32).to_be_bytes());
    for layer in keymap {
        h.update((layer.len() as u32).to_be_bytes());
        for row in layer {
            h.update((row.len() as u32).to_be_bytes());
            for kc in row {
                h.update(kc.to_be_bytes());
            }
        }
    }
    h.finalize().iter().take(8).map(|b| format!("{b:02x}")).collect()
}

/// 全レイヤーのキーマップだけを読む（履歴の照合・記録用。配列図やレイアウトオプションは読まない）。
pub fn read_state(kb: &mut ConnectedKeyboard) -> Result<KeymapState, HidError> {
    let (layers, rows, cols) = (kb.layers, kb.definition.rows, kb.definition.cols);
    let bytes = via::read_keymap_buffer(kb.dev.as_mut(), Keymap::byte_len(layers, rows, cols))?;
    let keymap =
        Keymap::from_be_bytes(layers, rows, cols, &bytes).map_err(|e| HidError::Protocol(e.to_string()))?;
    Ok(KeymapState {
        layers,
        rows,
        cols,
        keymap: keymap.to_nested(),
    })
}

/// 書いた後の状態から、書く前の状態を作る（書いたキーだけ `before` に戻す）。
pub fn state_before(after: &KeymapState, written: &[SetKeyResult]) -> KeymapState {
    let mut before = after.clone();
    for r in written {
        if let Some(v) = before
            .keymap
            .get_mut(r.layer as usize)
            .and_then(|l| l.get_mut(r.row as usize))
            .and_then(|row| row.get_mut(r.col as usize))
        {
            *v = r.before;
        }
    }
    before
}

/// 書く位置を検証する（範囲・配列図）。キーボードとは通信しない。
fn check_position(kb: &ConnectedKeyboard, pos: KeyPos) -> Result<(), ErrorBody> {
    // 範囲
    if pos.layer >= kb.layers || pos.row >= kb.definition.rows || pos.col >= kb.definition.cols {
        return Err(ErrorBody::new(
            ErrorCode::InvalidParams,
            format!(
                "範囲外です（layer={}, row={}, col={}。layers={}, rows={}, cols={}）",
                pos.layer, pos.row, pos.col, kb.layers, kb.definition.rows, kb.definition.cols
            ),
        ));
    }
    if !kb.definition.has_key(pos.row, pos.col) {
        return Err(ErrorBody::new(
            ErrorCode::InvalidParams,
            format!("({}, {}) は配列図に無いキーです", pos.row, pos.col),
        ));
    }
    Ok(())
}

/// 書く位置とキーコードを検証する（範囲・配列図・禁止キーコード）。キーボードとは通信しない。
fn check_target(kb: &ConnectedKeyboard, pos: KeyPos, keycode: u16) -> Result<(), ErrorBody> {
    check_position(kb, pos)?;

    // 禁止キーコード
    if is_forbidden(kb.keycode_version(), keycode) {
        return Err(ErrorBody::new(
            ErrorCode::ForbiddenKeycode,
            "QK_BOOT は書き込めません（必要なら Vial 公式アプリで unlock して書いてください）",
        ));
    }
    Ok(())
}

/// 書いてから読み直し、`keycode` と一致するか確かめる。
fn write_and_verify(kb: &mut ConnectedKeyboard, pos: KeyPos, keycode: u16) -> Result<u16, SetKeyError> {
    let dev = kb.dev.as_mut();
    via::set_keycode(dev, pos.layer, pos.row, pos.col, keycode).map_err(SetKeyError::Device)?;
    let after = via::get_keycode(dev, pos.layer, pos.row, pos.col).map_err(SetKeyError::Device)?;
    if after != keycode {
        return Err(SetKeyError::Rejected(ErrorBody::new(
            ErrorCode::VerifyFailed,
            format!("書いた後に読み直した値 0x{after:04X} が 0x{keycode:04X} と一致しません"),
        )));
    }
    Ok(after)
}

/// キー1個を書く。書く前に読み、書いた後に読み直して一致を確かめる。
///
/// 通信エラーは [`SetKeyError::Device`] で返す（呼び出し側がキーボードを切断扱いにするため）。
pub fn set_key_verified(kb: &mut ConnectedKeyboard, p: SetKeyParams) -> Result<SetKeyResult, SetKeyError> {
    // 1・2. 範囲と禁止キーコード
    let pos = KeyPos {
        layer: p.layer,
        row: p.row,
        col: p.col,
    };
    check_target(kb, pos, p.keycode).map_err(SetKeyError::Rejected)?;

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

    // 5・6. 書いて読み直す
    let after = write_and_verify(kb, pos, p.keycode)?;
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

/// [`apply_verified`] の結果。途中で止まっても、それまでに処理できたキーは `changes` に入る。
#[derive(Debug)]
pub struct ApplyReport {
    /// 処理できたキー（`params.changes` と同じ順。`written: false` を含む）。
    pub changes: Vec<SetKeyResult>,
    /// 失敗したときだけ。
    pub failure: Option<ApplyFailure>,
}

/// [`apply_verified`] の失敗。
#[derive(Debug)]
pub struct ApplyFailure {
    /// GUI に返すエラー（`data` 付き）。
    pub body: ErrorBody,
    /// 通信に失敗したときの元のエラー（呼び出し側がキーボードを切断扱いにするため）。
    pub device: Option<HidError>,
}

impl ApplyReport {
    fn rejected(body: ErrorBody) -> Self {
        Self {
            changes: Vec::new(),
            failure: Some(ApplyFailure { body, device: None }),
        }
    }

    /// 成功したときの result。失敗なら [`ApplyFailure`]。
    pub fn into_result(self) -> Result<ApplyResult, ApplyFailure> {
        match self.failure {
            None => Ok(ApplyResult {
                changes: self.changes,
                dry_run: None,
                guard: None,
                approval_id: None,
                history_id: None,
                trial: None,
            }),
            Some(f) => Err(f),
        }
    }
}

/// 複数キーをまとめて書く（ipc.md §4.7）。
///
/// 全件を検証 → 全件を読んで `expected` と照合 → 順に書いて読み直す。途中で失敗したらそこで止め、
/// 巻き戻さない（書けた分は `changes` に残る）。
pub fn apply_verified(kb: &mut ConnectedKeyboard, p: &ApplyParams) -> ApplyReport {
    // 1. 全件を検証（何も書かない）
    if p.changes.is_empty() {
        return ApplyReport::rejected(ErrorBody::new(ErrorCode::InvalidParams, "changes が空です"));
    }
    let mut seen = HashSet::new();
    let mut positions = Vec::with_capacity(p.changes.len());
    for c in &p.changes {
        let pos = KeyPos {
            layer: c.layer,
            row: c.row,
            col: c.col,
        };
        if !seen.insert(pos) {
            return ApplyReport::rejected(ErrorBody::new(
                ErrorCode::InvalidParams,
                format!(
                    "同じ位置が2回あります（layer={}, row={}, col={}）",
                    c.layer, c.row, c.col
                ),
            ));
        }
        if let Err(body) = check_target(kb, pos, c.keycode) {
            return ApplyReport::rejected(body);
        }
        positions.push(pos);
    }

    // 2. 全件を書く前に読み、expected と照合（1件でも違えば何も書かない）
    let mut befores = Vec::with_capacity(p.changes.len());
    for &pos in &positions {
        match via::get_keycode(kb.dev.as_mut(), pos.layer, pos.row, pos.col) {
            Ok(v) => befores.push(v),
            Err(e) => {
                let body = device_error(e.clone()).with_data(&ApplyPartialData {
                    applied: Vec::new(),
                    failed: location(pos),
                });
                return ApplyReport {
                    changes: Vec::new(),
                    failure: Some(ApplyFailure {
                        body,
                        device: Some(e),
                    }),
                };
            }
        }
    }
    let conflicts: Vec<KeyConflict> = p
        .changes
        .iter()
        .zip(&befores)
        .filter(|(c, before)| **before != c.expected)
        .map(|(c, &actual)| KeyConflict {
            layer: c.layer,
            row: c.row,
            col: c.col,
            expected: c.expected,
            actual,
        })
        .collect();
    if !conflicts.is_empty() {
        let body = ErrorBody::new(
            ErrorCode::Conflict,
            format!(
                "書く前に読んだ値が expected と違うキーがあります（{} キー）。何も書いていません",
                conflicts.len()
            ),
        )
        .with_data(&ApplyConflictData { conflicts });
        return ApplyReport::rejected(body);
    }

    // 3・4. 順に書いて読み直す。失敗したらそこで止める
    let mut changes = Vec::with_capacity(p.changes.len());
    for ((c, &pos), &before) in p.changes.iter().zip(&positions).zip(&befores) {
        if before == c.keycode {
            changes.push(SetKeyResult {
                layer: c.layer,
                row: c.row,
                col: c.col,
                before,
                after: before,
                written: false,
            });
            continue;
        }
        match write_and_verify(kb, pos, c.keycode) {
            Ok(after) => changes.push(SetKeyResult {
                layer: c.layer,
                row: c.row,
                col: c.col,
                before,
                after,
                written: true,
            }),
            Err(err) => {
                let device = match &err {
                    SetKeyError::Device(e) => Some(e.clone()),
                    SetKeyError::Rejected(_) => None,
                };
                let body = err.into_body().with_data(&ApplyPartialData {
                    applied: changes.clone(),
                    failed: location(pos),
                });
                return ApplyReport {
                    changes,
                    failure: Some(ApplyFailure { body, device }),
                };
            }
        }
    }
    ApplyReport {
        changes,
        failure: None,
    }
}

fn location(pos: KeyPos) -> KeyLocation {
    KeyLocation {
        layer: pos.layer,
        row: pos.row,
        col: pos.col,
    }
}

/// 書かずに、`p` を書いたらどうなるかを返す（`keymap.apply` の `dry_run`）。
///
/// 検証（空・重複・範囲・配列図）と、`state`（今の実機）との照合（`expected`）までやる。禁止キーコードは
/// ここでは断らない（ガードレールの検査結果として返すため）。`written` は常に `false`。
pub fn plan_apply(
    kb: &ConnectedKeyboard,
    state: &atelier_ipc::message::KeymapState,
    p: &ApplyParams,
) -> Result<Vec<SetKeyResult>, ErrorBody> {
    if p.changes.is_empty() {
        return Err(ErrorBody::new(ErrorCode::InvalidParams, "changes が空です"));
    }
    let mut seen = HashSet::new();
    let mut out = Vec::with_capacity(p.changes.len());
    let mut conflicts = Vec::new();
    for c in &p.changes {
        let pos = KeyPos {
            layer: c.layer,
            row: c.row,
            col: c.col,
        };
        if !seen.insert(pos) {
            return Err(ErrorBody::new(
                ErrorCode::InvalidParams,
                format!(
                    "同じ位置が2回あります（layer={}, row={}, col={}）",
                    c.layer, c.row, c.col
                ),
            ));
        }
        check_position(kb, pos)?;
        let actual = state.keymap[c.layer as usize][c.row as usize][c.col as usize];
        if actual != c.expected {
            conflicts.push(KeyConflict {
                layer: c.layer,
                row: c.row,
                col: c.col,
                expected: c.expected,
                actual,
            });
        }
        out.push(SetKeyResult {
            layer: c.layer,
            row: c.row,
            col: c.col,
            before: actual,
            after: c.keycode,
            written: false,
        });
    }
    if !conflicts.is_empty() {
        return Err(ErrorBody::new(
            ErrorCode::Conflict,
            format!(
                "書く前に読んだ値が expected と違うキーがあります（{} キー）。何も書いていません",
                conflicts.len()
            ),
        )
        .with_data(&ApplyConflictData { conflicts }));
    }
    Ok(out)
}
