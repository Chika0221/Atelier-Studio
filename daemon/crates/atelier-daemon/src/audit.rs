//! 監査ログ（上位仕様 G8）。`<config>/audit.jsonl` に JSON Lines で追記する。
//!
//! 全ての書き込み（GUI・CLI・エージェント）と、止めた・却下した・期限切れの試みを1行ずつ残す。
//! **打鍵の中身・マクロの入力テキストは入れない**（G9）。キーコードの番号とその位置だけを持つ。

use std::io::Write;
use std::path::PathBuf;

use atelier_ipc::message::AuditEntry;

const AUDIT_FILE: &str = "audit.jsonl";
/// これを超えたら `audit.jsonl.1` に回して新しく始める（1世代だけ残す）。
const ROTATE_BYTES: u64 = 5 * 1024 * 1024;
/// 読み出しの既定・上限。
pub const DEFAULT_LIMIT: usize = 100;
pub const MAX_LIMIT: usize = 1000;

#[derive(Clone)]
pub struct AuditLog {
    path: PathBuf,
}

impl AuditLog {
    pub fn new(config_dir: PathBuf) -> Self {
        Self {
            path: config_dir.join(AUDIT_FILE),
        }
    }

    /// 1行足す。失敗しても書き込み自体は止めない（ログに警告を出すだけ）。
    pub fn append(&self, entry: &AuditEntry) {
        if let Err(e) = self.try_append(entry) {
            log::warn!("監査ログを書けません: {e}");
        }
    }

    fn try_append(&self, entry: &AuditEntry) -> std::io::Result<()> {
        if let Some(dir) = self.path.parent() {
            std::fs::create_dir_all(dir)?;
        }
        if std::fs::metadata(&self.path).is_ok_and(|m| m.len() > ROTATE_BYTES) {
            let _ = std::fs::rename(&self.path, self.path.with_extension("jsonl.1"));
        }
        let mut line = serde_json::to_string(entry).map_err(std::io::Error::other)?;
        line.push('\n');
        let mut opts = std::fs::OpenOptions::new();
        opts.create(true).append(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            opts.mode(0o600);
        }
        // 1回の write で書く（別プロセスの追記と行が混ざらないように）
        opts.open(&self.path)?.write_all(line.as_bytes())
    }

    /// 新しい方から `limit` 件（`since` 以降だけ）。戻りは**古い順**。読めない行は飛ばす。
    pub fn list(&self, limit: Option<u32>, since: Option<&str>) -> Vec<AuditEntry> {
        let limit = (limit.map_or(DEFAULT_LIMIT, |n| n as usize)).clamp(1, MAX_LIMIT);
        let Ok(text) = std::fs::read_to_string(&self.path) else {
            return Vec::new();
        };
        let mut entries: Vec<AuditEntry> = text
            .lines()
            .filter_map(|l| serde_json::from_str::<AuditEntry>(l).ok())
            // RFC 3339（UTC・同じ桁数）なので文字列の順序が時刻の順序になる
            .filter(|e| since.is_none_or(|s| e.at.as_str() >= s))
            .collect();
        let skip = entries.len().saturating_sub(limit);
        entries.drain(..skip);
        entries
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use atelier_ipc::message::{AuditApproval, AuditResult, HistorySource};

    fn entry(at: &str, command: &str) -> AuditEntry {
        AuditEntry {
            at: at.into(),
            caller: HistorySource::Agent,
            command: command.into(),
            summary: "s".into(),
            result: AuditResult::Ok,
            approval: AuditApproval::Approved,
            approval_id: Some("p1".into()),
            history_id: Some(3),
            error_code: None,
            keyboard_uid: Some("uid".into()),
            changed_count: 0,
            changes: vec![],
        }
    }

    #[test]
    fn appends_lists_and_filters() {
        let dir = std::env::temp_dir().join(format!("atelier-audit-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let log = AuditLog::new(dir.clone());
        assert!(log.list(None, None).is_empty());
        for (i, at) in [
            "2026-12-19T10:00:00Z",
            "2026-12-19T11:00:00Z",
            "2026-12-19T12:00:00Z",
        ]
        .iter()
        .enumerate()
        {
            log.append(&entry(at, &format!("c{i}")));
        }
        let all = log.list(None, None);
        assert_eq!(all.len(), 3);
        assert_eq!(all[0].command, "c0", "古い順");
        assert_eq!(log.list(Some(2), None)[0].command, "c1", "新しい方から2件");
        assert_eq!(log.list(None, Some("2026-12-19T11:00:00Z")).len(), 2);
        // 壊れた行は飛ばす
        let path = dir.join(AUDIT_FILE);
        let mut text = std::fs::read_to_string(&path).unwrap();
        text.push_str("not json\n");
        std::fs::write(&path, text).unwrap();
        assert_eq!(log.list(None, None).len(), 3);
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(
                std::fs::metadata(&path).unwrap().permissions().mode() & 0o777,
                0o600
            );
        }
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
