//! マクロ・ユーザー定義アクション・承認記録のファイル（ipc.md「保存場所」）。
//!
//! ```text
//! <config>/
//! ├── macros/<id>.atmacro        マクロ（デーモンだけが書く）
//! ├── actions/<id>/action.atact   ユーザー定義アクション（人・AI が置く）
//! ├── actions/<id>/run.sh …
//! └── approvals.json              承認の記録（デーモンだけが書く）
//! ```
//!
//! ここは「ファイルを読む・書く・ハッシュを計算する」だけで、承認してよいかの判断はしない。
//! 状態を持たない（毎回ファイルを読み直す）ので、マクロ実行スレッドへ `clone` して渡してよい。

use std::collections::BTreeMap;
use std::io::Write;
use std::path::{Path, PathBuf};

use atelier_core::macros::is_valid_id;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

pub const MACRO_EXT: &str = "atmacro";
pub const ACTION_FILE: &str = "action.atact";
const APPROVALS_FILE: &str = "approvals.json";

/// アクションのディレクトリで読む上限（暴走したディレクトリでメモリを食わないため）。
const MAX_ACTION_FILES: usize = 256;
const MAX_ACTION_BYTES: u64 = 16 * 1024 * 1024;

/// SHA-256 を hex（64 文字）で。
pub fn sha256_hex(bytes: &[u8]) -> String {
    hex(&Sha256::digest(bytes))
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

/// アクションのディレクトリにあったファイル1個。
pub struct ScannedFile {
    /// `/` 区切りの相対パス。
    pub path: String,
    pub bytes: Vec<u8>,
    pub sha256: String,
}

/// アクションのディレクトリを読んだ結果。
pub struct ActionScan {
    /// 相対パス順。
    pub files: Vec<ScannedFile>,
    /// ディレクトリ全体のハッシュ（[`dir_hash`]）。
    pub hash: String,
    /// 読めなかった理由（シンボリックリンク・大きすぎる等）。あれば `invalid` 扱い。
    pub problem: Option<String>,
}

impl ActionScan {
    pub fn file(&self, path: &str) -> Option<&ScannedFile> {
        self.files.iter().find(|f| f.path == path)
    }
}

/// ディレクトリ全体のハッシュ。各ファイルの「パスの長さ・パス・中身の長さ・中身」を相対パス順に繋げた SHA-256。
///
/// 長さを前に置くので、パスと中身の境目をずらして同じハッシュを作ることはできない。
/// ファイルの追加・削除・改名・中身の変更のどれでも値が変わる。
pub fn dir_hash(files: &[ScannedFile]) -> String {
    let mut h = Sha256::new();
    for f in files {
        h.update((f.path.len() as u64).to_le_bytes());
        h.update(f.path.as_bytes());
        h.update((f.bytes.len() as u64).to_le_bytes());
        h.update(&f.bytes);
    }
    hex(&h.finalize())
}

/// `approvals.json`。デーモンだけが書く。
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct Approvals {
    #[serde(default = "format_one")]
    pub format: u32,
    #[serde(default)]
    pub macros: BTreeMap<String, MacroApproval>,
    #[serde(default)]
    pub actions: BTreeMap<String, ActionApproval>,
}

fn format_one() -> u32 {
    1
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct MacroApproval {
    /// 承認したときの `.atmacro` の SHA-256（= revision）。
    pub sha256: String,
    /// 承認した時刻（UNIX 秒）。
    pub approved_at: u64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ActionApproval {
    /// 承認したときのディレクトリ全体のハッシュ（[`dir_hash`]）。
    pub sha256: String,
    /// ファイルごとの SHA-256（再承認のときに「どれが変わったか」を出すため）。
    #[serde(default)]
    pub files: BTreeMap<String, String>,
    pub approved_at: u64,
}

pub fn now_unix() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

/// 設定ディレクトリの下のファイル群。
#[derive(Debug, Clone)]
pub struct Store {
    root: PathBuf,
}

impl Store {
    pub fn new(config_dir: PathBuf) -> Self {
        Self { root: config_dir }
    }

    pub fn macros_dir(&self) -> PathBuf {
        self.root.join("macros")
    }

    pub fn actions_dir(&self) -> PathBuf {
        self.root.join("actions")
    }

    pub fn action_dir(&self, id: &str) -> PathBuf {
        self.actions_dir().join(id)
    }

    fn macro_path(&self, id: &str) -> PathBuf {
        self.macros_dir().join(format!("{id}.{MACRO_EXT}"))
    }

    // --- マクロ ---------------------------------------------------------

    /// `macros/*.atmacro` の ID（使える ID のものだけ・ID 順）。
    pub fn macro_ids(&self) -> Vec<String> {
        let mut ids: Vec<String> = read_dir_names(&self.macros_dir())
            .into_iter()
            .filter_map(|name| name.strip_suffix(&format!(".{MACRO_EXT}")).map(str::to_owned))
            .filter(|id| is_valid_id(id))
            .collect();
        ids.sort();
        ids
    }

    /// その ID のマクロのファイルがあるか（読めなくても、あれば `true`）。
    pub fn macro_exists(&self, id: &str) -> bool {
        is_valid_id(id) && std::fs::symlink_metadata(self.macro_path(id)).is_ok()
    }

    /// `.atmacro` の中身。無ければ `None`。
    pub fn read_macro(&self, id: &str) -> std::io::Result<Option<Vec<u8>>> {
        if !is_valid_id(id) {
            return Ok(None);
        }
        match std::fs::read(self.macro_path(id)) {
            Ok(b) => Ok(Some(b)),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(None),
            Err(e) => Err(e),
        }
    }

    /// `.atmacro` を書く（一時ファイルに書いてから rename するので、書きかけを読まれない）。
    pub fn write_macro(&self, id: &str, bytes: &[u8]) -> std::io::Result<()> {
        assert!(is_valid_id(id), "検証済みの ID だけを渡すこと");
        write_atomic(&self.macros_dir(), &self.macro_path(id), bytes)
    }

    pub fn delete_macro(&self, id: &str) -> std::io::Result<()> {
        match std::fs::remove_file(self.macro_path(id)) {
            Err(e) if e.kind() != std::io::ErrorKind::NotFound => Err(e),
            _ => Ok(()),
        }
    }

    // --- ユーザー定義アクション -----------------------------------------

    /// `actions/*/` の ID（使える ID のディレクトリだけ・ID 順）。
    pub fn action_ids(&self) -> Vec<String> {
        let dir = self.actions_dir();
        let mut ids: Vec<String> = read_dir_names(&dir)
            .into_iter()
            .filter(|id| is_valid_id(id))
            .filter(|id| {
                // シンボリックリンクのディレクトリも一覧には出す（scan で invalid にする）
                std::fs::symlink_metadata(dir.join(id))
                    .map(|m| m.is_dir() || m.file_type().is_symlink())
                    .unwrap_or(false)
            })
            .collect();
        ids.sort();
        ids
    }

    /// その ID のアクションのディレクトリ（シンボリックリンクを含む）があるか。
    pub fn action_exists(&self, id: &str) -> bool {
        is_valid_id(id) && std::fs::symlink_metadata(self.action_dir(id)).is_ok()
    }

    /// アクションのディレクトリを全部読む。ディレクトリが無ければ `None`。
    pub fn scan_action(&self, id: &str) -> std::io::Result<Option<ActionScan>> {
        if !is_valid_id(id) {
            return Ok(None);
        }
        let dir = self.action_dir(id);
        let meta = match std::fs::symlink_metadata(&dir) {
            Ok(m) => m,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(None),
            Err(e) => return Err(e),
        };
        let mut files = Vec::new();
        let mut problem = None;
        if meta.file_type().is_symlink() {
            problem = Some("ディレクトリがシンボリックリンクです".to_string());
        } else if meta.is_dir() {
            let mut total = 0u64;
            walk(&dir, "", &mut files, &mut total, &mut problem)?;
        } else {
            return Ok(None);
        }
        files.sort_by(|a, b| a.path.cmp(&b.path));
        let hash = dir_hash(&files);
        Ok(Some(ActionScan { files, hash, problem }))
    }

    /// アクションのディレクトリを消す。
    pub fn remove_action_dir(&self, id: &str) -> std::io::Result<()> {
        assert!(is_valid_id(id), "検証済みの ID だけを渡すこと");
        let dir = self.action_dir(id);
        // シンボリックリンクならリンクだけ消す（リンク先を消さない）
        match std::fs::symlink_metadata(&dir) {
            Ok(m) if m.file_type().is_symlink() => std::fs::remove_file(&dir),
            Ok(_) => std::fs::remove_dir_all(&dir),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(()),
            Err(e) => Err(e),
        }
    }

    // --- 承認記録 --------------------------------------------------------

    /// `approvals.json` を読む。無い・壊れているときは空（＝何も承認されていない。安全側）。
    pub fn load_approvals(&self) -> Approvals {
        let path = self.root.join(APPROVALS_FILE);
        match std::fs::read(&path) {
            Ok(b) => serde_json::from_slice(&b).unwrap_or_else(|e| {
                log::warn!(
                    "{} が壊れているので、承認記録を空として扱います: {e}",
                    path.display()
                );
                Approvals::default()
            }),
            Err(_) => Approvals::default(),
        }
    }

    pub fn save_approvals(&self, approvals: &Approvals) -> std::io::Result<()> {
        let bytes = serde_json::to_vec_pretty(approvals)?;
        write_atomic(&self.root, &self.root.join(APPROVALS_FILE), &bytes)
    }
}

fn read_dir_names(dir: &Path) -> Vec<String> {
    std::fs::read_dir(dir)
        .map(|rd| {
            rd.filter_map(Result::ok)
                .filter_map(|e| e.file_name().into_string().ok())
                .collect()
        })
        .unwrap_or_default()
}

/// ディレクトリを再帰的に読む。シンボリックリンクは辿らず、見つけたら `problem` に書く
/// （リンク先の変更はハッシュで捕まえられないので、承認・実行させない）。
fn walk(
    dir: &Path,
    prefix: &str,
    out: &mut Vec<ScannedFile>,
    total: &mut u64,
    problem: &mut Option<String>,
) -> std::io::Result<()> {
    for entry in std::fs::read_dir(dir)? {
        let entry = entry?;
        let Ok(name) = entry.file_name().into_string() else {
            problem.get_or_insert_with(|| "UTF-8 でないファイル名があります".into());
            continue;
        };
        let rel = if prefix.is_empty() {
            name.clone()
        } else {
            format!("{prefix}/{name}")
        };
        let ft = entry.file_type()?;
        if ft.is_symlink() {
            problem.get_or_insert_with(|| format!("シンボリックリンクがあります: {rel}"));
            continue;
        }
        if ft.is_dir() {
            walk(&entry.path(), &rel, out, total, problem)?;
            continue;
        }
        if !ft.is_file() {
            problem.get_or_insert_with(|| format!("通常のファイルでないものがあります: {rel}"));
            continue;
        }
        if out.len() >= MAX_ACTION_FILES {
            problem.get_or_insert_with(|| format!("ファイルが多すぎます（{MAX_ACTION_FILES} 個まで）"));
            return Ok(());
        }
        let bytes = std::fs::read(entry.path())?;
        *total += bytes.len() as u64;
        if *total > MAX_ACTION_BYTES {
            problem.get_or_insert_with(|| "ファイルが大きすぎます（合計 16 MiB まで）".into());
            return Ok(());
        }
        out.push(ScannedFile {
            sha256: sha256_hex(&bytes),
            path: rel,
            bytes,
        });
    }
    Ok(())
}

/// 一時ファイルに書いてから rename する。Linux では本人だけが読める `0600`。
///
/// 履歴（`history.json`）の保存でも使う。
pub(crate) fn write_atomic(dir: &Path, path: &Path, bytes: &[u8]) -> std::io::Result<()> {
    std::fs::create_dir_all(dir)?;
    let tmp = path.with_extension("tmp");
    let _ = std::fs::remove_file(&tmp);
    let mut opts = std::fs::OpenOptions::new();
    opts.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        opts.mode(0o600);
    }
    let mut f = opts.open(&tmp)?;
    f.write_all(bytes)?;
    f.sync_all()?;
    drop(f);
    std::fs::rename(&tmp, path)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::macros::tests::TempDir;

    #[test]
    fn macro_files_round_trip_and_list() {
        let tmp = TempDir::new("store-macro");
        let store = Store::new(tmp.path().to_path_buf());
        assert!(store.macro_ids().is_empty());
        store.write_macro("b", b"{}").unwrap();
        store.write_macro("a", b"[]").unwrap();
        // 拡張子違い・使えない ID は一覧に出ない
        std::fs::write(store.macros_dir().join("x.json"), b"").unwrap();
        std::fs::write(store.macros_dir().join("Bad.atmacro"), b"").unwrap();
        assert_eq!(store.macro_ids(), vec!["a", "b"]);
        assert_eq!(store.read_macro("a").unwrap().unwrap(), b"[]");
        assert_eq!(store.read_macro("../a").unwrap(), None);
        store.delete_macro("a").unwrap();
        assert_eq!(store.read_macro("a").unwrap(), None);
        store.delete_macro("a").unwrap(); // 2 回目も通る
    }

    #[test]
    fn dir_hash_changes_on_edit_add_remove_and_rename() {
        let tmp = TempDir::new("store-hash");
        let store = Store::new(tmp.path().to_path_buf());
        let dir = store.action_dir("act");
        std::fs::create_dir_all(dir.join("lib")).unwrap();
        std::fs::write(dir.join("run.sh"), "echo 1").unwrap();
        std::fs::write(dir.join("lib/x.sh"), "x").unwrap();
        let h0 = store.scan_action("act").unwrap().unwrap();
        assert_eq!(
            h0.files.iter().map(|f| f.path.as_str()).collect::<Vec<_>>(),
            ["lib/x.sh", "run.sh"]
        );
        assert!(h0.problem.is_none());
        let hash = |s: &Store| s.scan_action("act").unwrap().unwrap().hash;
        assert_eq!(hash(&store), h0.hash, "読み直しても同じ");

        std::fs::write(dir.join("run.sh"), "echo 2").unwrap();
        let h1 = hash(&store);
        assert_ne!(h1, h0.hash);
        std::fs::write(dir.join("new.sh"), "").unwrap();
        let h2 = hash(&store);
        assert_ne!(h2, h1, "空のファイルを足しても変わる");
        std::fs::remove_file(dir.join("new.sh")).unwrap();
        assert_eq!(hash(&store), h1);
        std::fs::rename(dir.join("lib/x.sh"), dir.join("lib/y.sh")).unwrap();
        assert_ne!(hash(&store), h1, "改名でも変わる");
    }

    #[cfg(unix)]
    #[test]
    fn symlinks_are_reported() {
        let tmp = TempDir::new("store-link");
        let store = Store::new(tmp.path().to_path_buf());
        let dir = store.action_dir("act");
        std::fs::create_dir_all(&dir).unwrap();
        std::os::unix::fs::symlink("/etc/hostname", dir.join("run.sh")).unwrap();
        let scan = store.scan_action("act").unwrap().unwrap();
        assert!(scan.problem.unwrap().contains("シンボリックリンク"));
    }

    #[test]
    fn approvals_round_trip_and_broken_file_is_empty() {
        let tmp = TempDir::new("store-approvals");
        let store = Store::new(tmp.path().to_path_buf());
        assert_eq!(store.load_approvals(), Approvals::default());
        let mut a = Approvals::default();
        a.macros.insert(
            "m".into(),
            MacroApproval {
                sha256: "x".into(),
                approved_at: 1,
            },
        );
        store.save_approvals(&a).unwrap();
        assert_eq!(store.load_approvals(), a);
        std::fs::write(tmp.path().join("approvals.json"), b"{broken").unwrap();
        assert_eq!(store.load_approvals(), Approvals::default());
    }
}
