//! 外部コマンドを「タイムアウト付きで」実行する（Unix 共通）。
//!
//! - 子プロセスは**新しいプロセスグループ**で起動し、タイムアウトしたらグループごと `SIGKILL` する
//!   （`sh -c "a | b"` の孫プロセスまで止めるため）
//! - stdin への書き込みと stdout の読み取りは別スレッドで行う（パイプが詰まって互いに待ち合うのを避ける）
//! - stderr は常に捨てる。stdout も受け取ったものを**ログに出さない**
//!
//! 待ち方は `try_wait` を 10ms ごとに確かめる方式。std に「タイムアウト付きの wait」が無いため。
//! これはマクロ実行用のスレッドの中だけで、デーモン本体（HID・IPC）は止めない。

use std::io::{Read, Write};
use std::os::unix::process::CommandExt;
use std::process::{Child, Command, Stdio};
use std::sync::mpsc;
use std::thread;
use std::time::{Duration, Instant};

use super::{CommandOutput, PlatformError};

/// stdout を受け取る上限（暴走したコマンドでメモリを食わないため）。
const MAX_STDOUT: u64 = 16 * 1024 * 1024;
const POLL: Duration = Duration::from_millis(10);
/// 子が終わった後、stdout が閉じるのを待つ時間。
const STDOUT_GRACE: Duration = Duration::from_millis(500);

/// `cmd` を実行して終了を待つ。`program` はエラーメッセージ用の名前。
pub fn run(
    mut cmd: Command,
    program: &str,
    stdin: Option<&[u8]>,
    capture_stdout: bool,
    timeout: Duration,
) -> Result<CommandOutput, PlatformError> {
    cmd.stdin(if stdin.is_some() {
        Stdio::piped()
    } else {
        Stdio::null()
    })
    .stdout(if capture_stdout {
        Stdio::piped()
    } else {
        Stdio::null()
    })
    .stderr(Stdio::null())
    // 新しいプロセスグループ（pgid = 子の pid）。タイムアウト時にグループごと kill する
    .process_group(0);
    let mut child = cmd.spawn().map_err(|e| spawn_error(program, &e))?;

    // stdin は別スレッドで書いて閉じる（書き終わる前に子が stdout を吐き始めても詰まらない）
    let writer = match (stdin, child.stdin.take()) {
        (Some(data), Some(mut pipe)) => {
            let data = data.to_vec();
            Some(thread::spawn(move || {
                // 子が先に終わって EPIPE になっても気にしない
                let _ = pipe.write_all(&data);
            }))
        }
        _ => None,
    };
    let reader = child.stdout.take().map(|pipe| {
        let (tx, rx) = mpsc::channel();
        thread::spawn(move || {
            let mut buf = Vec::new();
            let _ = pipe.take(MAX_STDOUT).read_to_end(&mut buf);
            let _ = tx.send(buf);
        });
        rx
    });

    let deadline = Instant::now() + timeout;
    let status = loop {
        match child.try_wait() {
            Ok(Some(status)) => break status,
            Ok(None) if Instant::now() >= deadline => {
                kill_group(&mut child);
                if let Some(w) = writer {
                    let _ = w.join();
                }
                return Err(PlatformError::Timeout(timeout));
            }
            Ok(None) => thread::sleep(POLL),
            Err(e) => {
                kill_group(&mut child);
                return Err(PlatformError::Failed(format!(
                    "{program} の終了を待てません: {e}"
                )));
            }
        }
    };
    if let Some(w) = writer {
        let _ = w.join();
    }
    // 子が終わっても、孫が stdout を握っていると読み終わらない。少し待っても終わらなければグループの残りを止める。
    // （孫が居る＝グループが残っている間は、その pgid が別のプロセスに使い回されることは無いので安全）
    let stdout = match reader {
        Some(rx) => match rx.recv_timeout(STDOUT_GRACE) {
            Ok(buf) => buf,
            Err(_) => {
                kill_group_quietly(child.id());
                rx.recv().unwrap_or_default()
            }
        },
        None => Vec::new(),
    };
    Ok(CommandOutput {
        code: status.code(),
        stdout,
    })
}

fn spawn_error(program: &str, e: &std::io::Error) -> PlatformError {
    match e.kind() {
        std::io::ErrorKind::NotFound => PlatformError::NotFound(format!("{program} が見つかりません")),
        std::io::ErrorKind::PermissionDenied => {
            PlatformError::PermissionDenied(format!("{program} を実行する権限がありません"))
        }
        _ => PlatformError::Failed(format!("{program} を起動できません: {e}")),
    }
}

/// プロセスグループごと SIGKILL して、子を回収する。
fn kill_group(child: &mut Child) {
    kill_group_quietly(child.id());
    let _ = child.kill();
    let _ = child.wait();
}

/// `kill -KILL -- -<pgid>`。外部の `kill` を使うのは、libc などの依存を足さないため。
fn kill_group_quietly(pgid: u32) {
    let _ = Command::new("kill")
        .args(["-KILL", "--", &format!("-{pgid}")])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status();
}

/// 終了を待たずに起動し、終わったら別スレッドで回収する（ゾンビを残さない）。
pub fn spawn_detached(mut cmd: Command, program: &str) -> Result<(), PlatformError> {
    cmd.stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .process_group(0);
    let mut child = cmd.spawn().map_err(|e| spawn_error(program, &e))?;
    thread::Builder::new()
        .name("macro-reaper".into())
        .spawn(move || {
            let _ = child.wait();
        })
        .map_err(|e| PlatformError::Failed(format!("スレッドを起動できません: {e}")))?;
    Ok(())
}

#[cfg(test)]
mod tests {
    //! 本物の `sh` で確かめる（デスクトップへの入力は無い）。

    use super::*;

    fn sh(script: &str) -> Command {
        let mut c = Command::new("sh");
        c.arg("-c").arg(script);
        c
    }

    #[test]
    fn captures_stdout_and_passes_stdin() {
        let out = run(
            sh("tr a-z A-Z"),
            "sh",
            Some(b"hello"),
            true,
            Duration::from_secs(5),
        )
        .unwrap();
        assert_eq!(out.code, Some(0));
        assert_eq!(out.stdout, b"HELLO");
    }

    #[test]
    fn reports_exit_code() {
        let out = run(sh("exit 3"), "sh", None, false, Duration::from_secs(5)).unwrap();
        assert_eq!(out.code, Some(3));
    }

    #[test]
    fn timeout_kills_the_whole_group() {
        let dir = std::env::temp_dir().join(format!("atelier-proc-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let marker = dir.join("survived");
        // 孫プロセス（sleep の後に marker を作る）まで止まること
        let script = format!("(sleep 1; touch '{}') & sleep 5", marker.display());
        let start = Instant::now();
        let err = run(sh(&script), "sh", None, true, Duration::from_millis(200))
            .err()
            .unwrap();
        assert_eq!(err, PlatformError::Timeout(Duration::from_millis(200)));
        assert!(start.elapsed() < Duration::from_secs(3), "{:?}", start.elapsed());
        thread::sleep(Duration::from_millis(1300));
        assert!(!marker.exists(), "孫プロセスが生き残っています");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn missing_program_is_not_found() {
        let err = run(
            Command::new("atelier-no-such-command"),
            "atelier-no-such-command",
            None,
            false,
            Duration::from_secs(1),
        )
        .err()
        .unwrap();
        assert!(matches!(err, PlatformError::NotFound(_)));
    }
}
