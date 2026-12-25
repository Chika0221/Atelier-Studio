//! キーマップの適用済みの履歴（ipc.md §4.17〜§4.21、上位仕様 7.3.2）。
//!
//! - [`KeyboardHistory`]: キーボード1台ぶんの履歴（1本の線と現在地）。ファイルも HID も触らない純粋なロジック
//! - [`HistoryService`]: キーボード UID ごとの履歴を持ち、`<config>/history.json` に保存する。`App` のスレッドで動く
//!
//! HID を読むのは `App` 側（キーボードを持っているのは `App` だけ）。ここには読んだ結果（[`KeymapState`]）を渡す。
//!
//! GUI からの Undo / Redo / goto はデーモンが書き込まない（[`HistoryService::plan_move`] は状態を返すだけ）。
//! CLI・トレイ用の「その場で書く Undo」を足すときは、`plan_move` で行き先の状態を得て書き込み、
//! [`HistoryService::record_write`] に行き先を `goto` として渡せばよい。

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

use atelier_ipc::message::{
    ErrorBody, ErrorCode, HistoryChange, HistoryEntry, HistoryListResult, HistoryMoveResult, HistorySource,
    HistorySummary, KeyDiff, KeymapState,
};
use serde::{Deserialize, Serialize};

use crate::macros::store::{now_unix, write_atomic};

#[cfg(test)]
mod tests;

/// 1台あたりに残す件数（上位仕様 7.3.2「直近 50 件」。G6 と共通）。
pub const MAX_ENTRIES: usize = 50;
const HISTORY_FILE: &str = "history.json";
const BROKEN_SUFFIX: &str = "broken";
const FORMAT: u32 = 1;

// ---------------------------------------------------------------------------
// キーボード1台ぶんの履歴（純粋なロジック）
// ---------------------------------------------------------------------------

/// キーボード1台ぶんの履歴。`history.json` の `keyboards.<uid>` の中身。
///
/// 現在地 `cursor` は「実機が今この位置の状態のはず」という位置（ipc.md「現在地」）。
/// `0` は一番古い項目より前、それ以外は項目の `id`（その項目の `after` の状態）。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct KeyboardHistory {
    #[serde(default)]
    pub cursor: u64,
    #[serde(default = "first_id")]
    pub next_id: u64,
    /// 古い順。
    #[serde(default)]
    pub entries: Vec<HistoryEntry>,
}

fn first_id() -> u64 {
    1
}

/// Undo / Redo / goto の行き先の指定。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Move {
    Undo,
    Redo,
    Goto(u64),
}

impl Default for KeyboardHistory {
    fn default() -> Self {
        Self::new()
    }
}

impl KeyboardHistory {
    pub fn new() -> Self {
        Self {
            cursor: 0,
            next_id: 1,
            entries: Vec::new(),
        }
    }

    fn index_of(&self, id: u64) -> Option<usize> {
        self.entries.iter().position(|e| e.id == id)
    }

    /// その位置があるか（`0` は項目が1件以上あれば有る）。
    pub fn has_position(&self, pos: u64) -> bool {
        if pos == 0 {
            !self.entries.is_empty()
        } else {
            self.index_of(pos).is_some()
        }
    }

    /// その位置の状態。項目が無い・位置が無いなら `None`。
    pub fn state_at(&self, pos: u64) -> Option<&KeymapState> {
        if pos == 0 {
            return self.entries.first().map(|e| e.before());
        }
        self.index_of(pos).map(|i| self.entries[i].after())
    }

    /// 現在地の状態（実機が今この状態のはず）。
    pub fn current(&self) -> Option<&KeymapState> {
        self.state_at(self.cursor)
    }

    /// 現在地の1つ前の位置。現在地が `0` なら `None`。
    pub fn prev_position(&self) -> Option<u64> {
        if self.cursor == 0 {
            return None;
        }
        let i = self.index_of(self.cursor)?;
        Some(if i == 0 { 0 } else { self.entries[i - 1].id })
    }

    /// 現在地の1つ後の位置（Redo 側の先頭）。無ければ `None`。
    pub fn next_position(&self) -> Option<u64> {
        let i = if self.cursor == 0 {
            0
        } else {
            self.index_of(self.cursor)? + 1
        };
        self.entries.get(i).map(|e| e.id)
    }

    /// 項目。
    pub fn entry(&self, id: u64) -> Option<&HistoryEntry> {
        self.index_of(id).map(|i| &self.entries[i])
    }

    /// 新しい1件を足す。Redo 側（現在地より後ろ）は捨て、[`MAX_ENTRIES`] を超えたら古い順に捨てる。
    /// 現在地は足した項目になる。
    pub fn push(
        &mut self,
        source: HistorySource,
        before: KeymapState,
        after: KeymapState,
        at: String,
    ) -> &HistoryEntry {
        // Redo 側を捨てる
        let keep = if self.cursor == 0 {
            0
        } else {
            self.index_of(self.cursor).map_or(self.entries.len(), |i| i + 1)
        };
        self.entries.truncate(keep);

        let diff = before.diff(&after);
        let id = self.next_id.max(1);
        self.next_id = id + 1;
        self.entries.push(HistoryEntry {
            id,
            at,
            source,
            summary: summarize(source, &diff),
            change: HistoryChange::Keymap { before, after },
            approval: None,
        });
        if self.entries.len() > MAX_ENTRIES {
            let over = self.entries.len() - MAX_ENTRIES;
            self.entries.drain(..over);
        }
        self.cursor = id;
        self.entries.last().expect("今足した")
    }

    /// 実機（`actual`）を現在地の状態と照合し、違えば外部変更の1件を足す（ipc.md「外部変更の取り込み」）。
    pub fn reconcile(&mut self, actual: &KeymapState, at: impl FnOnce() -> String) -> Reconciled {
        let Some(current) = self.current() else {
            // 履歴が空なら基準が無いので足さない
            return Reconciled::Same;
        };
        if !current.same_shape(actual) {
            // 同じ UID でファームを焼き直したなど。違う形の状態へは戻せないので捨てる（id は振り直さない）
            self.entries.clear();
            self.cursor = 0;
            return Reconciled::Reset;
        }
        if current == actual {
            return Reconciled::Same;
        }
        let before = current.clone();
        let entry = self.push(HistorySource::External, before, actual.clone(), at());
        Reconciled::Recorded(entry.to_summary())
    }

    /// 一覧（ipc.md §4.17）。
    pub fn list(&self, uid: &str) -> HistoryListResult {
        HistoryListResult {
            keyboard_uid: uid.to_owned(),
            cursor: self.cursor,
            entries: self.entries.iter().map(HistoryEntry::to_summary).collect(),
        }
    }
}

/// [`KeyboardHistory::reconcile`] の結果。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Reconciled {
    /// 一致した（または履歴が空）。何も変えていない。
    Same,
    /// 外部変更を記録した。
    Recorded(HistorySummary),
    /// 形が違ったので履歴を捨てた。
    Reset,
}

impl Reconciled {
    fn changed(&self) -> bool {
        !matches!(self, Self::Same)
    }
}

/// `before` / `after` を取り出す（今は keymap だけ）。
trait EntryStates {
    fn before(&self) -> &KeymapState;
    fn after(&self) -> &KeymapState;
}

impl EntryStates for HistoryEntry {
    fn before(&self) -> &KeymapState {
        let HistoryChange::Keymap { before, .. } = &self.change;
        before
    }
    fn after(&self) -> &KeymapState {
        let HistoryChange::Keymap { after, .. } = &self.change;
        after
    }
}

/// 人が読む要約。キーコードの名前はデーモンが持たないので 16 進（GUI は `changes` から自分で作る）。
///
/// - 1キー: `L2 R1C4: 0x0009 → 0x00F0`
/// - 複数: `3 キー（L0, L2）`
/// - 外部変更はどちらも頭に `外部変更 ` を付ける
pub fn summarize(source: HistorySource, diff: &[KeyDiff]) -> String {
    let body = match diff {
        [] => "変更なし".to_owned(),
        [d] => format!(
            "L{} R{}C{}: 0x{:04X} → 0x{:04X}",
            d.layer, d.row, d.col, d.before, d.after
        ),
        many => {
            let mut layers: Vec<u8> = many.iter().map(|d| d.layer).collect();
            layers.dedup(); // diff は layer 順なので隣どうしの重複を消せば足りる
            let layers: Vec<String> = layers.iter().map(|l| format!("L{l}")).collect();
            format!("{} キー（{}）", many.len(), layers.join(", "))
        }
    };
    match source {
        HistorySource::External => format!("外部変更 {body}"),
        HistorySource::Trial => format!("試し打ちの復帰 {body}"),
        _ => body,
    }
}

/// UNIX 秒を RFC 3339（UTC）に。日付ライブラリを足さないため自前で計算する
/// （Howard Hinnant の civil_from_days。グレゴリオ暦）。
pub fn rfc3339_utc(secs: u64) -> String {
    let days = (secs / 86_400) as i64;
    let rem = secs % 86_400;
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let y = yoe + era * 400 + i64::from(m <= 2);
    format!(
        "{y:04}-{m:02}-{d:02}T{:02}:{:02}:{:02}Z",
        rem / 3600,
        rem % 3600 / 60,
        rem % 60
    )
}

fn now() -> String {
    rfc3339_utc(now_unix())
}

// ---------------------------------------------------------------------------
// UID ごとの履歴とファイル
// ---------------------------------------------------------------------------

/// `history.json` の中身。
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
struct HistoryFile {
    format: u32,
    #[serde(default)]
    keyboards: BTreeMap<String, KeyboardHistory>,
}

/// キーボード UID ごとの履歴。起動時に `history.json` を読み、変えるたびに書く（デーモンだけが書くので読み直さない）。
pub struct HistoryService {
    dir: PathBuf,
    keyboards: BTreeMap<String, KeyboardHistory>,
}

impl HistoryService {
    /// `<config>/history.json` を読む。無ければ空。読めない・形式が違うなら退避して空から始める。
    pub fn load(config_dir: PathBuf) -> Self {
        let path = config_dir.join(HISTORY_FILE);
        let keyboards = match std::fs::read(&path) {
            Ok(bytes) => match serde_json::from_slice::<HistoryFile>(&bytes) {
                Ok(f) if f.format == FORMAT => f.keyboards,
                Ok(f) => {
                    set_aside(&path, &format!("知らない format {}", f.format));
                    BTreeMap::new()
                }
                Err(e) => {
                    set_aside(&path, &e.to_string());
                    BTreeMap::new()
                }
            },
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => BTreeMap::new(),
            Err(e) => {
                log::warn!("{} を読めません（空の履歴で始めます）: {e}", path.display());
                BTreeMap::new()
            }
        };
        Self {
            dir: config_dir,
            keyboards,
        }
    }

    fn save(&self) {
        let file = HistoryFile {
            format: FORMAT,
            keyboards: self.keyboards.clone(),
        };
        let result = serde_json::to_vec(&file)
            .map_err(std::io::Error::other)
            .and_then(|bytes| write_atomic(&self.dir, &self.dir.join(HISTORY_FILE), &bytes));
        if let Err(e) = result {
            log::warn!("履歴を保存できません: {e}");
        }
    }

    /// その UID の履歴（無ければ空）。
    pub fn keyboard(&self, uid: &str) -> KeyboardHistory {
        self.keyboards
            .get(uid)
            .cloned()
            .unwrap_or_else(KeyboardHistory::new)
    }

    fn keyboard_mut(&mut self, uid: &str) -> &mut KeyboardHistory {
        self.keyboards.entry(uid.to_owned()).or_default()
    }

    /// 現在地（イベント用）。
    pub fn cursor(&self, uid: &str) -> u64 {
        self.keyboards.get(uid).map_or(0, |h| h.cursor)
    }

    /// 戻せる変更があるか（トレイの表示用。実機との照合はしない）。
    pub fn can_undo(&self, uid: &str) -> bool {
        self.keyboards
            .get(uid)
            .is_some_and(|h| h.prev_position().is_some())
    }

    /// 外部変更の取り込み。変えたら `true`（呼び出し側が §5.8 を送る）。
    pub fn import(&mut self, uid: &str, actual: &KeymapState) -> bool {
        let r = self.keyboard_mut(uid).reconcile(actual, now);
        match &r {
            Reconciled::Recorded(s) => log::info!("外部変更を履歴に記録しました（{uid}）: {}", s.summary),
            Reconciled::Reset => log::warn!(
                "キーボード {uid} のレイヤー数・行数・列数が履歴と違うので、履歴を捨てて空から始めます"
            ),
            Reconciled::Same => {}
        }
        let changed = r.changed();
        if changed {
            self.save();
        }
        changed
    }

    /// 書き込みの記録（ipc.md「記録の規則」）。変えたら `true`。
    ///
    /// `before` が現在地の状態と違えば先に外部変更を足す。`goto` があり `after` がその位置の状態と同じなら、
    /// 足さずに現在地を動かす。`before == after`（何も変わっていない）なら何もしない。
    #[cfg(test)]
    pub fn record_write(
        &mut self,
        uid: &str,
        source: HistorySource,
        before: KeymapState,
        after: KeymapState,
        goto: Option<u64>,
    ) -> bool {
        self.record_write_with(uid, source, before, after, goto, None)
            .is_some()
    }

    /// [`Self::record_write`] に承認 ID を付けられる版。変えたら、記録した位置（項目の id か goto 先）を返す。
    pub fn record_write_with(
        &mut self,
        uid: &str,
        source: HistorySource,
        before: KeymapState,
        after: KeymapState,
        goto: Option<u64>,
        approval: Option<String>,
    ) -> Option<u64> {
        if before == after {
            return None;
        }
        let h = self.keyboard_mut(uid);
        let reconciled = h.reconcile(&before, now);
        let goto = goto.filter(|&pos| h.state_at(pos) == Some(&after));
        match goto {
            Some(pos) => h.cursor = pos,
            None => {
                h.push(source, before, after, now());
                if let Some(last) = h.entries.last_mut() {
                    last.approval = approval;
                }
            }
        }
        let pos = h.cursor;
        if let Reconciled::Reset = reconciled {
            log::warn!("キーボード {uid} の形が履歴と違うので、履歴を捨てました");
        }
        self.save();
        Some(pos)
    }

    /// 現在地だけを動かす（状態が変わらない移動のとき。Undo の行き先が今と同じ状態など）。
    pub fn set_cursor(&mut self, uid: &str, pos: u64) {
        let h = self.keyboard_mut(uid);
        if h.has_position(pos) && h.cursor != pos {
            h.cursor = pos;
            self.save();
        }
    }

    /// 一覧（ipc.md §4.17）。
    pub fn list(&self, uid: &str) -> HistoryListResult {
        self.keyboard(uid).list(uid)
    }

    /// 1件（ipc.md §4.18）。
    pub fn get(&self, uid: &str, id: u64) -> Result<HistoryEntry, ErrorBody> {
        self.keyboards
            .get(uid)
            .and_then(|h| h.entry(id))
            .cloned()
            .ok_or_else(|| ErrorBody::new(ErrorCode::NotFound, format!("履歴に id {id} の項目がありません")))
    }

    /// GUI 向けの Undo / Redo / goto（ipc.md §4.19〜§4.21）。**書き込まない**。
    ///
    /// 実機（`actual`）を現在地と照合し、違えば外部変更を先に足す。戻り値の `bool` は履歴を変えたか
    /// （エラーのときも外部変更を足していれば `true`。呼び出し側が §5.8 を送る）。
    pub fn plan_move(
        &mut self,
        uid: &str,
        actual: &KeymapState,
        mv: Move,
    ) -> (Result<HistoryMoveResult, ErrorBody>, bool) {
        let h = self.keyboard_mut(uid);
        let reconciled = h.reconcile(actual, now);
        let external = match &reconciled {
            Reconciled::Recorded(s) => Some(s.clone()),
            _ => None,
        };
        let result = Self::destination(h, mv).map(|(pos, entry)| HistoryMoveResult {
            cursor: pos,
            keymap: h.state_at(pos).expect("行き先は有る位置").clone(),
            entry: entry.map(HistoryEntry::to_summary),
            external,
        });
        let changed = reconciled.changed();
        if changed {
            self.save();
        }
        (result, changed)
    }

    /// 行き先の位置と、戻す / やり直す / 行き先の項目。
    fn destination(h: &KeyboardHistory, mv: Move) -> Result<(u64, Option<&HistoryEntry>), ErrorBody> {
        let not_found = |m: &str| ErrorBody::new(ErrorCode::NotFound, m);
        match mv {
            Move::Undo => {
                let pos = h
                    .prev_position()
                    .ok_or_else(|| not_found("戻せる変更がありません"))?;
                Ok((pos, h.entry(h.cursor)))
            }
            Move::Redo => {
                let pos = h
                    .next_position()
                    .ok_or_else(|| not_found("やり直せる変更がありません"))?;
                Ok((pos, h.entry(pos)))
            }
            Move::Goto(pos) => {
                if !h.has_position(pos) {
                    return Err(not_found(&format!("履歴に id {pos} の項目がありません")));
                }
                Ok((pos, h.entry(pos)))
            }
        }
    }
}

/// 読めないファイルを `history.json.broken` に退避する（次の保存で上書きして失わないように）。
fn set_aside(path: &Path, reason: &str) {
    let aside = path.with_extension(format!("json.{BROKEN_SUFFIX}"));
    match std::fs::rename(path, &aside) {
        Ok(()) => log::warn!(
            "{} を読めないので {} に退避し、空の履歴で始めます: {reason}",
            path.display(),
            aside.display()
        ),
        Err(e) => log::warn!(
            "{} を読めず、退避もできません（空の履歴で始めます）: {reason} / {e}",
            path.display()
        ),
    }
}
