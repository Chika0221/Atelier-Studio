//! トレイの「ウィンドウを開く」から設定 GUI を起動する。
//!
//! GUI はデーモンの実行ファイルと同じフォルダにある（配布物の並べ方。`scripts/build_all.sh`・
//! `packaging/windows/make_zip.ps1`）。開発中の `cargo run` ではそこに無いので、エラーを返すだけにする。
//!
//! 起動した GUI はデーモンと切り離す（デーモンが終わっても閉じない）。

use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};

/// 実行ファイル名（`linux/CMakeLists.txt`・`windows/CMakeLists.txt` の `BINARY_NAME`）。
#[cfg(not(windows))]
const GUI_BINARY: &str = "atelier_studio";
#[cfg(windows)]
const GUI_BINARY: &str = "atelier_studio.exe";

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Launch {
    Started,
    /// 前に起動した GUI がまだ動いている（接続する前にもう一度押された場合など）。
    AlreadyRunning,
}

/// GUI を起動する口。テストでは何も起動しない偽物に差し替える。
pub trait GuiLauncher: Send {
    fn launch(&mut self) -> Result<Launch, String>;
}

/// 起動できない（[`crate::app::App`] の既定）。
pub struct NoLauncher;

impl GuiLauncher for NoLauncher {
    fn launch(&mut self) -> Result<Launch, String> {
        Err("このデーモンからは GUI を起動できません".into())
    }
}

pub struct ProcessLauncher {
    path: Option<PathBuf>,
    /// `Arc<AtomicBool>` は複数のスレッドで共有できる旗。終了を待つスレッドが下ろす。
    running: Arc<AtomicBool>,
}

impl ProcessLauncher {
    pub fn new(path: Option<PathBuf>) -> Self {
        Self {
            path,
            running: Arc::default(),
        }
    }

    /// デーモンの実行ファイルと同じフォルダの GUI を使う。
    pub fn beside_current_exe() -> Self {
        let exe = std::env::current_exe().ok();
        Self::new(exe.as_deref().and_then(Path::parent).map(|d| d.join(GUI_BINARY)))
    }
}

/// GUI を起動するコマンド。
fn command(path: &Path, under_systemd: bool) -> Command {
    // systemd のサービスを止めると、同じ cgroup の子プロセスも一緒に止められる。
    // 別の scope に移してから起動して、GUI が道連れにならないようにする
    let mut cmd = if under_systemd {
        let mut c = Command::new("systemd-run");
        c.args(["--user", "--scope", "--quiet", "--collect", "--"])
            .arg(path);
        c
    } else {
        Command::new(path)
    };
    cmd.stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    // 別のプロセスグループにして、端末の Ctrl+C がデーモンと一緒に GUI へ届かないようにする
    #[cfg(unix)]
    {
        use std::os::unix::process::CommandExt;
        cmd.process_group(0);
    }
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        const CREATE_NEW_PROCESS_GROUP: u32 = 0x0000_0200;
        cmd.creation_flags(CREATE_NEW_PROCESS_GROUP);
    }
    cmd
}

impl GuiLauncher for ProcessLauncher {
    fn launch(&mut self) -> Result<Launch, String> {
        if self.running.load(Ordering::SeqCst) {
            return Ok(Launch::AlreadyRunning);
        }
        let Some(path) = self.path.as_deref().filter(|p| p.is_file()) else {
            return Err(format!(
                "GUI が見つかりません（{}）。開発中は `flutter run` で起動してください",
                self.path
                    .as_deref()
                    .map_or_else(|| GUI_BINARY.into(), |p| p.display().to_string())
            ));
        };
        // systemd が起動したプロセスには INVOCATION_ID が付く
        let under_systemd = cfg!(target_os = "linux") && std::env::var_os("INVOCATION_ID").is_some();
        let mut child = command(path, under_systemd)
            .spawn()
            .or_else(|e| {
                if under_systemd {
                    command(path, false).spawn()
                } else {
                    Err(e)
                }
            })
            .map_err(|e| format!("GUI を起動できません: {e}"))?;
        self.running.store(true, Ordering::SeqCst);
        // 終了を待たないとゾンビプロセスが残る。状態機械を止めないよう別スレッドで待つ
        let running = self.running.clone();
        let waiter = std::thread::Builder::new()
            .name("gui-wait".into())
            .spawn(move || {
                let _ = child.wait();
                running.store(false, Ordering::SeqCst);
            });
        if let Err(e) = waiter {
            log::warn!("GUI の終了を待てません: {e}");
            self.running.store(false, Ordering::SeqCst);
        }
        Ok(Launch::Started)
    }
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;
    use crate::macros::tests::TempDir;
    use std::time::{Duration, Instant};

    #[test]
    fn missing_gui_is_an_error() {
        let mut l = ProcessLauncher::new(Some("/nonexistent/atelier_studio".into()));
        assert!(l.launch().unwrap_err().contains("見つかりません"));
        assert!(ProcessLauncher::new(None).launch().is_err());
    }

    #[test]
    fn does_not_start_twice_while_running_and_reaps_the_child() {
        let tmp = TempDir::new("gui-launcher");
        // GUI の代わりに `cat`。fifo を開いて、書き手が閉じるまで終わらない
        let fifo = tmp.path().join("fifo");
        assert!(Command::new("mkfifo").arg(&fifo).status().unwrap().success());
        let script = tmp.path().join("gui.sh");
        std::fs::write(&script, format!("#!/bin/sh\nexec cat '{}'\n", fifo.display())).unwrap();
        std::fs::set_permissions(&script, std::os::unix::fs::PermissionsExt::from_mode(0o755)).unwrap();

        let mut l = ProcessLauncher::new(Some(script));
        assert_eq!(l.launch(), Ok(Launch::Started));
        assert_eq!(l.launch(), Ok(Launch::AlreadyRunning));

        // 開いて閉じると cat が終わる
        drop(std::fs::OpenOptions::new().write(true).open(&fifo).unwrap());
        let end = Instant::now() + Duration::from_secs(10);
        while l.running.load(Ordering::SeqCst) {
            assert!(Instant::now() < end, "終了を検知できない");
            std::thread::sleep(Duration::from_millis(10));
        }
    }
}
