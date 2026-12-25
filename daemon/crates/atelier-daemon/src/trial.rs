//! 試し打ちの記録と期限（ipc.md §4.38〜§4.40）。
//!
//! - 記録（どのキーを何から何にしたか）は `<config>/trial.json` に、**キーボードへ書く前に**保存する。
//!   デーモンが落ちても、次の起動でこのファイルを読んで元に戻せる
//! - 期限はメモリだけで持つ。起動直後に記録が残っていれば「復帰待ち」（期限なし）になる
//! - 同時に持つのは1件だけ
//!
//! HID には触らない（書くのは [`crate::app`]）。時刻は引数の `Instant` で受けるので、テストで進められる。

use std::io;
use std::path::PathBuf;
use std::time::{Duration, Instant};

use atelier_ipc::message::{KeyDiff, TrialStatus};
use serde::{Deserialize, Serialize};

use crate::macros::store::write_atomic;

const TRIAL_FILE: &str = "trial.json";
const FORMAT: u32 = 1;

/// `trial.json` の中身。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct TrialRecord {
    pub format: u32,
    pub keyboard_uid: String,
    pub seconds: u32,
    /// `before` が元の値、`after` が試している値。
    pub changes: Vec<KeyDiff>,
    /// 適用で足した履歴の項目（監査ログ用）。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub history_id: Option<u64>,
}

impl TrialRecord {
    pub fn new(keyboard_uid: String, seconds: u32, changes: Vec<KeyDiff>) -> Self {
        Self {
            format: FORMAT,
            keyboard_uid,
            seconds,
            changes,
            history_id: None,
        }
    }
}

pub struct TrialService {
    dir: PathBuf,
    record: Option<TrialRecord>,
    /// 期限。`None` は「復帰待ち」（期限が切れた・起動前の残り・書き込みの途中）。
    deadline: Option<Instant>,
}

impl TrialService {
    /// 記録を読む。残っていれば復帰待ち。読めないファイルは退避する。
    pub fn load(config_dir: PathBuf) -> Self {
        let path = config_dir.join(TRIAL_FILE);
        let record = match std::fs::read(&path) {
            Ok(bytes) => match serde_json::from_slice::<TrialRecord>(&bytes) {
                Ok(r) if r.format == FORMAT => {
                    log::warn!(
                        "未確定の試し打ちが残っています。キーボード {} が繋がったら元に戻します",
                        r.keyboard_uid
                    );
                    Some(r)
                }
                _ => {
                    let aside = path.with_extension("json.broken");
                    log::warn!(
                        "{} を読めないので {} に退避します。試し打ちの値が残っていたら `atelier undo` で戻してください",
                        path.display(),
                        aside.display()
                    );
                    let _ = std::fs::rename(&path, aside);
                    None
                }
            },
            Err(e) => {
                if e.kind() != io::ErrorKind::NotFound {
                    log::warn!("{} を読めません: {e}", path.display());
                }
                None
            }
        };
        Self {
            dir: config_dir,
            record,
            deadline: None,
        }
    }

    pub fn record(&self) -> Option<&TrialRecord> {
        self.record.as_ref()
    }

    /// 期限（`run` ループの待ち時間）。試し打ち中だけ `Some`。
    pub fn deadline(&self) -> Option<Instant> {
        self.deadline
    }

    fn save(&self, record: &TrialRecord) -> io::Result<()> {
        let bytes = serde_json::to_vec(record).map_err(io::Error::other)?;
        write_atomic(&self.dir, &self.dir.join(TRIAL_FILE), &bytes)
    }

    /// キーボードへ書く前に記録を保存する。保存できなければ何も持たない（呼び出し側は書かない）。
    pub fn begin(&mut self, record: TrialRecord) -> io::Result<()> {
        self.save(&record)?;
        self.record = Some(record);
        self.deadline = None;
        Ok(())
    }

    /// 書けたので期限を数え始める。
    pub fn start(&mut self, now: Instant, history_id: Option<u64>) {
        let Some(mut record) = self.record.take() else {
            return;
        };
        record.history_id = history_id;
        // 失敗しても、復帰に要る中身は `begin` で保存済み
        if let Err(e) = self.save(&record) {
            log::warn!("試し打ちの記録を更新できません: {e}");
        }
        self.deadline = Some(now + Duration::from_secs(u64::from(record.seconds)));
        self.record = Some(record);
    }

    /// 期限が来ていれば復帰待ちにして `true`。
    pub fn expire(&mut self, now: Instant) -> bool {
        if self.deadline.is_some_and(|d| d <= now) {
            self.deadline = None;
            true
        } else {
            false
        }
    }

    /// 残り秒数（切り上げ）。復帰待ちは `0`。
    pub fn remaining_secs(&self, now: Instant) -> u32 {
        self.deadline.map_or(0, |d| {
            d.saturating_duration_since(now).as_millis().div_ceil(1000) as u32
        })
    }

    pub fn status(&self, now: Instant) -> Option<TrialStatus> {
        self.record.as_ref().map(|r| TrialStatus {
            keyboard_uid: r.keyboard_uid.clone(),
            seconds: r.seconds,
            remaining_secs: self.remaining_secs(now),
            changed_count: r.changes.len() as u32,
        })
    }

    /// 終える（ファイルを消す）。消せなければ記録を持ったままにする（次の起動で勝手に戻さないように、
    /// 維持の側はこのエラーを呼び出し元に返す）。
    pub fn finish(&mut self) -> io::Result<()> {
        match std::fs::remove_file(self.dir.join(TRIAL_FILE)) {
            Err(e) if e.kind() != io::ErrorKind::NotFound => return Err(e),
            _ => {}
        }
        self.record = None;
        self.deadline = None;
        Ok(())
    }

    /// ファイルを消せなくても忘れる（元に戻し終えた後。残っていても次の起動で戻すキーが無い）。
    pub fn discard(&mut self) {
        if let Err(e) = self.finish() {
            log::warn!("試し打ちの記録を消せません: {e}");
            self.record = None;
            self.deadline = None;
        }
    }
}
