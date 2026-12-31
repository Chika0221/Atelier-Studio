//! デーモンの二重起動を防ぐ（設定ディレクトリの `daemon.lock` を排他ロックする）。
//!
//! 2つ動くと、後から起動した方が `daemon.json` を上書きし、同じキーボードを2つのプロセスが開いてしまう。
//!
//! PID をファイルに書いて調べる方式と違い、ファイルのロックはプロセスが終わる（落ちた場合も含む）と
//! OS が外す。`daemon.lock` が残っていても、次の起動を妨げない。
//!
//! Rust では、値を持つ変数がスコープを抜けると後片付け（`Drop`。Dart の `dispose` に近いが、
//! 自動で呼ばれる）が走る。ロック中の [`File`] を手放すとファイルが閉じ、ロックも外れるので、
//! 呼び出し側はプロセスが終わるまで [`InstanceLock`] を変数に持ち続ける
//! （`let _lock = …` は保持する。`let _ = …` はその場で捨てる）。

use std::fs::{File, OpenOptions, TryLockError};
use std::io;
use std::path::Path;

/// ロックファイルの名前。
const LOCK_FILE_NAME: &str = "daemon.lock";

/// 持っている間だけロックが有効。
#[derive(Debug)]
pub struct InstanceLock {
    /// 読み書きはしない。閉じない（ロックを外さない）ために持つ。
    _file: File,
}

/// `dir` のロックを取る。`dir` が無ければ作る。
///
/// 別のデーモンが持っていれば、待たずに `Ok(None)` を返す。
pub fn acquire(dir: &Path) -> io::Result<Option<InstanceLock>> {
    std::fs::create_dir_all(dir)?;
    let file = OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .open(dir.join(LOCK_FILE_NAME))?;
    match file.try_lock() {
        Ok(()) => Ok(Some(InstanceLock { _file: file })),
        Err(TryLockError::WouldBlock) => Ok(None),
        Err(TryLockError::Error(e)) => Err(e),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::macros::tests::TempDir;

    #[test]
    fn second_lock_in_same_dir_is_refused() {
        let tmp = TempDir::new("single-instance");
        let _first = acquire(tmp.path()).unwrap().expect("1回目は取れる");
        assert!(acquire(tmp.path()).unwrap().is_none());
    }

    #[test]
    fn lock_is_released_when_dropped() {
        let tmp = TempDir::new("single-instance");
        // まだ無いディレクトリは作る
        let dir = tmp.path().join("atelier");
        let first = acquire(&dir).unwrap().expect("1回目は取れる");
        drop(first);
        // 並行するテストが子プロセスを起動すると、exec までの一瞬は子もロックのファイルを開いている
        let end = std::time::Instant::now() + std::time::Duration::from_secs(5);
        while acquire(&dir).unwrap().is_none() {
            assert!(std::time::Instant::now() < end, "drop してもロックが外れない");
            std::thread::sleep(std::time::Duration::from_millis(10));
        }
    }

    #[test]
    fn different_dirs_do_not_conflict() {
        let a = TempDir::new("single-instance");
        let b = TempDir::new("single-instance");
        let _a = acquire(a.path()).unwrap().expect("a は取れる");
        assert!(acquire(b.path()).unwrap().is_some());
    }
}
