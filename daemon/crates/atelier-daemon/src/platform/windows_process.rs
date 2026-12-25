//! Windows で外部コマンドを「タイムアウト付きで」実行する（[`super::process`] の Windows 版）。
//!
//! - コンソール窓を出さない（`CREATE_NO_WINDOW`）
//! - 子を Job Object に入れ、タイムアウトしたら孫まで一緒に止める
//! - stdin への書き込みと stdout の読み取りは別スレッド（パイプが詰まって互いに待ち合うのを避ける）
//! - stderr は常に捨てる。stdout も受け取ったものを**ログに出さない**

use std::io::{Read, Write};
use std::os::windows::io::AsRawHandle;
use std::os::windows::process::CommandExt;
use std::process::{Child, Command, Stdio};
use std::sync::mpsc;
use std::thread;
use std::time::{Duration, Instant};

use ::windows::Win32::Foundation::{CloseHandle, HANDLE};
use ::windows::Win32::System::JobObjects::{AssignProcessToJobObject, CreateJobObjectW, TerminateJobObject};

use super::{CommandOutput, PlatformError};

const CREATE_NO_WINDOW: u32 = 0x0800_0000;
/// stdout を受け取る上限（暴走したコマンドでメモリを食わないため）。
const MAX_STDOUT: u64 = 16 * 1024 * 1024;
const POLL: Duration = Duration::from_millis(10);
/// 子が終わった後、stdout が閉じるのを待つ時間。
const STDOUT_GRACE: Duration = Duration::from_millis(500);

/// Job Object の持ち手。drop でハンドルを閉じる。
///
/// 「閉じたら中のプロセスも止める」設定はしない。正常に終わったスクリプトが起動したアプリ
/// （`Start-Process` など）まで止まってしまうため。止めるのは [`Job::terminate`] を呼んだときだけ。
struct Job(HANDLE);

impl Job {
    /// 子を入れた Job を作る。
    ///
    /// 起動してから入れるまでの一瞬に作られた孫は Job に入らないが、PowerShell の読み込みの方がずっと長い。
    fn with(child: &Child) -> ::windows::core::Result<Self> {
        // SAFETY: 名前も属性も無い Job を作るだけ。ハンドルは Self が持ち、Drop で閉じる
        let job = Self(unsafe { CreateJobObjectW(None, None) }?);
        // SAFETY: どちらのハンドルも呼び出しの間は生きている（child は借用中）
        unsafe { AssignProcessToJobObject(job.0, HANDLE(child.as_raw_handle())) }?;
        Ok(job)
    }

    fn terminate(&self) {
        // SAFETY: 自分が持っている有効な Job のハンドル
        let _ = unsafe { TerminateJobObject(self.0, 1) };
    }
}

impl Drop for Job {
    fn drop(&mut self) {
        // SAFETY: 作ったハンドルを1回だけ閉じる
        let _ = unsafe { CloseHandle(self.0) };
    }
}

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
    .creation_flags(CREATE_NO_WINDOW);
    let mut child = cmd.spawn().map_err(|e| spawn_error(program, &e))?;
    let job = match Job::with(&child) {
        Ok(job) => job,
        Err(e) => {
            // 孫を止められないまま走らせない
            let _ = child.kill();
            let _ = child.wait();
            return Err(PlatformError::Failed(format!("{program} を管理できません: {e}")));
        }
    };

    // 書き込みスレッドは待たない（子が読まずに終わればパイプが壊れて終わる）
    if let (Some(data), Some(mut pipe)) = (stdin, child.stdin.take()) {
        let data = data.to_vec();
        thread::spawn(move || {
            let _ = pipe.write_all(&data);
        });
    }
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
            Ok(None) if Instant::now() < deadline => thread::sleep(POLL),
            other => {
                job.terminate();
                let _ = child.kill();
                let _ = child.wait();
                return Err(match other {
                    Err(e) => PlatformError::Failed(format!("{program} の終了を待てません: {e}")),
                    _ => PlatformError::Timeout(timeout),
                });
            }
        }
    };
    // 子が終わっても、孫が stdout を握っていると読み終わらない。少し待っても終わらなければ残りを止める
    let stdout = match reader {
        Some(rx) => match rx.recv_timeout(STDOUT_GRACE) {
            Ok(buf) => buf,
            Err(_) => {
                job.terminate();
                rx.recv_timeout(STDOUT_GRACE).unwrap_or_default()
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
