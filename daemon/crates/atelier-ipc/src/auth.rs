//! 接続ファイル（`daemon.json`）とトークン（ipc.md §1.1）。

use std::io::Write;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

/// 接続ファイルの名前。
pub const CONNECTION_FILE_NAME: &str = "daemon.json";

/// `daemon.json` の中身。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ConnectionFile {
    pub protocol_version: u32,
    pub port: u16,
    pub token: String,
    pub pid: u32,
}

/// ランダム 32 バイトの hex（64 文字）。
pub fn generate_token() -> std::io::Result<String> {
    let mut buf = [0u8; 32];
    getrandom::fill(&mut buf).map_err(|e| std::io::Error::other(e.to_string()))?;
    Ok(buf.iter().map(|b| format!("{b:02x}")).collect())
}

/// 長さの違いで早く抜けない比較（トークンの照合用）。
pub fn token_eq(a: &str, b: &str) -> bool {
    let (a, b) = (a.as_bytes(), b.as_bytes());
    let mut diff = (a.len() ^ b.len()) as u8;
    for i in 0..a.len().max(b.len()) {
        diff |= a.get(i).copied().unwrap_or(0) ^ b.get(i).copied().unwrap_or(0);
    }
    diff == 0
}

/// `dir/daemon.json` に書く。Linux では本人だけが読める `0600` で作る。
///
/// 一時ファイルに書いてから rename するので、GUI が書きかけを読むことは無い。
pub fn write_connection_file(dir: &Path, file: &ConnectionFile) -> std::io::Result<PathBuf> {
    std::fs::create_dir_all(dir)?;
    let path = dir.join(CONNECTION_FILE_NAME);
    let tmp = dir.join(format!("{CONNECTION_FILE_NAME}.tmp"));
    let _ = std::fs::remove_file(&tmp);

    let mut opts = std::fs::OpenOptions::new();
    opts.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        opts.mode(0o600);
    }
    let mut f = opts.open(&tmp)?;
    f.write_all(serde_json::to_string(file)?.as_bytes())?;
    f.sync_all()?;
    drop(f);
    std::fs::rename(&tmp, &path)?;
    Ok(path)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn token_is_64_hex_chars_and_random() {
        let a = generate_token().unwrap();
        let b = generate_token().unwrap();
        assert_eq!(a.len(), 64);
        assert!(a.chars().all(|c| c.is_ascii_hexdigit()));
        assert_ne!(a, b);
    }

    #[test]
    fn token_comparison() {
        assert!(token_eq("abcd", "abcd"));
        assert!(!token_eq("abcd", "abce"));
        assert!(!token_eq("abcd", "abc"));
        assert!(!token_eq("", "a"));
    }

    #[test]
    fn writes_file_with_private_permissions() {
        let dir = std::env::temp_dir().join(format!("atelier-ipc-test-{}", std::process::id()));
        let file = ConnectionFile {
            protocol_version: 1,
            port: 1234,
            token: "t".into(),
            pid: 42,
        };
        let path = write_connection_file(&dir, &file).unwrap();
        let read: ConnectionFile = serde_json::from_str(&std::fs::read_to_string(&path).unwrap()).unwrap();
        assert_eq!(read, file);
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mode = std::fs::metadata(&path).unwrap().permissions().mode() & 0o777;
            assert_eq!(mode, 0o600);
        }
        // 2 回目（上書き）も通る
        write_connection_file(&dir, &file).unwrap();
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
