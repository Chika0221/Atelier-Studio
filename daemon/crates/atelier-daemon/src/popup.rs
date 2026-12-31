//! 画面下のポップアップを出す口。
//!
//! 本番の [`ProcessPopup`] は、デーモンの実行ファイルと同じフォルダの `atelier-popup` を起動し、
//! 標準入力に表示内容を1行ずつ書く（[`atelier_core::popup`]）。表示中のプロセスがあれば中身を更新し、
//! 終わっていれば起動し直す。出せないとき（実行ファイルが無い・layer-shell が無い・Linux 以外）は
//! デスクトップ通知にする。
//!
//! 子プロセスは専用のスレッドが持つ。状態機械のスレッドはチャネルに送るだけで待たない。

use atelier_core::popup::PopupMessage;

use crate::notify::Notifier;

/// ポップアップを出す口。テストでは記録する偽物に差し替える。
pub trait Popup: Send {
    fn show(&mut self, message: PopupMessage);
}

/// 何もしない（[`crate::app::App`] の既定）。
pub struct NoPopup;

impl Popup for NoPopup {
    fn show(&mut self, _: PopupMessage) {}
}

/// ポップアップの代わりにデスクトップ通知を出す。
fn fall_back(notifier: &dyn Notifier, message: &PopupMessage) {
    // 通知の本文はマークアップと解釈されることがあるので、Linux では文を見出し（プレーンテキスト）に置く。
    // Windows は本文が空だと通知が出ないので、本文に置く
    if cfg!(windows) {
        notifier.notify("Atelier", &message.text());
    } else {
        notifier.notify(&message.text(), "");
    }
}

/// この OS の既定。
pub fn default_popup() -> Box<dyn Popup> {
    #[cfg(target_os = "linux")]
    {
        Box::new(ProcessPopup::beside_current_exe(crate::notify::default_notifier()))
    }
    #[cfg(not(target_os = "linux"))]
    {
        Box::new(NotifyPopup(crate::notify::default_notifier()))
    }
}

/// 通知だけで知らせる（ポップアップが未対応の OS）。
#[cfg(not(target_os = "linux"))]
struct NotifyPopup(Box<dyn Notifier>);

#[cfg(not(target_os = "linux"))]
impl Popup for NotifyPopup {
    fn show(&mut self, message: PopupMessage) {
        fall_back(self.0.as_ref(), &message);
    }
}

#[cfg(target_os = "linux")]
pub use process::ProcessPopup;

#[cfg(target_os = "linux")]
mod process {
    use std::ffi::OsString;
    use std::io::{BufRead, BufReader, Write};
    use std::path::{Path, PathBuf};
    use std::process::{Child, ChildStdin, Command, ExitStatus, Stdio};
    use std::sync::mpsc::{self, Receiver, RecvTimeoutError, Sender};
    use std::thread;
    #[cfg(test)]
    use std::thread::JoinHandle;
    use std::time::Duration;

    use atelier_core::popup::{ACK, PopupMessage};

    use super::{Popup, fall_back};
    use crate::notify::Notifier;

    const POPUP_BINARY: &str = "atelier-popup";
    /// 返事を待つ時間（起動直後は GTK の初期化を含む）。
    const ACK_TIMEOUT: Duration = Duration::from_secs(5);
    /// 子が動いている間、終了を確かめる間隔。
    const REAP_INTERVAL: Duration = Duration::from_millis(200);

    pub struct ProcessPopup {
        tx: Sender<PopupMessage>,
        /// テストで処理の終わりを待つため。
        #[cfg(test)]
        worker: JoinHandle<()>,
    }

    impl ProcessPopup {
        /// デーモンの実行ファイルと同じフォルダの `atelier-popup` を使う。
        pub fn beside_current_exe(notifier: Box<dyn Notifier>) -> Self {
            let exe = std::env::current_exe().ok();
            let program = exe
                .as_deref()
                .and_then(Path::parent)
                .map_or_else(|| PathBuf::from(POPUP_BINARY), |d| d.join(POPUP_BINARY));
            Self::new(program, Vec::new(), notifier)
        }

        pub fn new(program: PathBuf, args: Vec<OsString>, notifier: Box<dyn Notifier>) -> Self {
            let (tx, rx) = mpsc::channel();
            let worker = Worker {
                program,
                args,
                notifier,
                running: None,
            };
            let spawned = thread::Builder::new()
                .name("popup".into())
                .spawn(move || worker.run(&rx));
            // 起動できなければ受け口が捨てられ、`show` が失敗する
            if let Err(e) = &spawned {
                log::warn!("ポップアップ用のスレッドを起動できません: {e}");
            }
            Self {
                tx,
                #[cfg(test)]
                worker: spawned.expect("テスト用のスレッドを起動できる"),
            }
        }

        /// 送った分を処理し終えて、子が終わるまで待つ。
        #[cfg(test)]
        pub fn finish(self) {
            drop(self.tx);
            self.worker.join().unwrap();
        }
    }

    impl Popup for ProcessPopup {
        fn show(&mut self, message: PopupMessage) {
            if self.tx.send(message).is_err() {
                log::warn!("ポップアップを出せません");
            }
        }
    }

    /// 起動中の `atelier-popup`。
    struct Running {
        child: Child,
        stdin: ChildStdin,
        /// 返事の受け口。子の標準出力が閉じると切断される。
        acks: Receiver<()>,
    }

    struct Worker {
        program: PathBuf,
        args: Vec<OsString>,
        notifier: Box<dyn Notifier>,
        running: Option<Running>,
    }

    /// 送れなかった理由。
    enum Failure {
        /// 返事の前に終了した。
        Exited,
        /// 返事が来ない。
        Stuck,
    }

    impl Worker {
        fn run(mut self, rx: &Receiver<PopupMessage>) {
            loop {
                let next = if self.running.is_some() {
                    rx.recv_timeout(REAP_INTERVAL)
                } else {
                    rx.recv().map_err(|_| RecvTimeoutError::Disconnected)
                };
                match next {
                    Ok(message) => self.deliver(&message),
                    // 表示を終えた子を回収する（ゾンビを残さない）
                    Err(RecvTimeoutError::Timeout) => self.reap_finished(),
                    Err(RecvTimeoutError::Disconnected) => break,
                }
            }
            // 入力を閉じると、表示中のものを時間まで出してから終わる
            if let Some(Running { mut child, stdin, .. }) = self.running.take() {
                drop(stdin);
                let _ = child.wait();
            }
        }

        fn reap_finished(&mut self) {
            if let Some(running) = self.running.as_mut()
                && let Ok(Some(status)) = running.child.try_wait()
            {
                log_status(status);
                self.running = None;
            }
        }

        /// 1件を届ける。出せなければ通知にする。
        fn deliver(&mut self, message: &PopupMessage) {
            self.reap_finished();
            if self.running.is_some() {
                match self.send(message) {
                    Ok(()) => return,
                    // ちょうど終わるところだった。1回だけ起動し直して送る
                    Err(Failure::Exited) => {}
                    Err(Failure::Stuck) => return fall_back(self.notifier.as_ref(), message),
                }
            }
            match self.start() {
                Ok(running) => {
                    self.running = Some(running);
                    if self.send(message).is_err() {
                        fall_back(self.notifier.as_ref(), message);
                    }
                }
                Err(e) => {
                    log::warn!("{} を起動できません: {e}", self.program.display());
                    fall_back(self.notifier.as_ref(), message);
                }
            }
        }

        fn start(&self) -> std::io::Result<Running> {
            let mut child = Command::new(&self.program)
                .args(&self.args)
                .stdin(Stdio::piped())
                .stdout(Stdio::piped())
                // 読めない行などのログは、デーモンのログに混ぜる
                .stderr(Stdio::inherit())
                .spawn()?;
            let (Some(stdin), Some(stdout)) = (child.stdin.take(), child.stdout.take()) else {
                unreachable!("piped を指定した");
            };
            let (tx, acks) = mpsc::channel();
            let reader = thread::Builder::new().name("popup-ack".into()).spawn(move || {
                for line in BufReader::new(stdout).lines() {
                    let Ok(line) = line else { break };
                    if line == ACK && tx.send(()).is_err() {
                        break;
                    }
                }
            });
            if let Err(e) = reader {
                let _ = child.kill();
                let _ = child.wait();
                return Err(e);
            }
            Ok(Running { child, stdin, acks })
        }

        /// 起動中の子に1行書いて返事を待つ。失敗したら子を回収して `running` を空にする。
        fn send(&mut self, message: &PopupMessage) -> Result<(), Failure> {
            let Some(running) = self.running.as_mut() else {
                return Err(Failure::Exited);
            };
            let written = serde_json::to_string(message)
                .map_err(std::io::Error::from)
                .and_then(|line| writeln!(running.stdin, "{line}"));
            let failure = match written {
                Ok(()) => match running.acks.recv_timeout(ACK_TIMEOUT) {
                    Ok(()) => return Ok(()),
                    Err(RecvTimeoutError::Timeout) => Failure::Stuck,
                    Err(RecvTimeoutError::Disconnected) => Failure::Exited,
                },
                Err(_) => Failure::Exited,
            };
            if let Some(mut running) = self.running.take() {
                // 自分が起動した子だけを止める（すでに終わっていれば何も起きない）
                if matches!(failure, Failure::Stuck) {
                    log::warn!("atelier-popup が応答しないので止めます");
                    let _ = running.child.kill();
                }
                match running.child.wait() {
                    Ok(status) if matches!(failure, Failure::Exited) => log_status(status),
                    Ok(_) => {}
                    Err(e) => log::warn!("atelier-popup の終了を待てません: {e}"),
                }
            }
            Err(failure)
        }
    }

    fn log_status(status: ExitStatus) {
        if !status.success() {
            log::warn!("atelier-popup が失敗しました: {status}");
        }
    }

    #[cfg(test)]
    mod tests {
        use atelier_core::popup::{Action, Target};

        use super::*;
        use crate::macros::tests::TempDir;
        use crate::notify::RecordingNotifier;

        fn message(name: &str) -> PopupMessage {
            PopupMessage::Connection {
                target: Target::Keyboard,
                action: Action::Connected,
                name: name.into(),
                layout: None,
            }
        }

        /// `atelier-popup` の代わりの sh スクリプト。起動ごとに `$dir/starts` へ、受け取った行を
        /// `$dir/lines` へ足す。`body` がその後の振る舞い。
        fn run(body: &str, names: &[&str]) -> (usize, Vec<String>, Vec<(String, String)>) {
            let tmp = TempDir::new("popup");
            let dir = tmp.path().display();
            let script = tmp.path().join("popup.sh");
            let text = format!(
                "echo x >>'{dir}/starts'\ntake() {{ IFS= read -r line && printf '%s\\n' \"$line\" >>'{dir}/lines'; }}\n{body}\n"
            );
            std::fs::write(&script, text).unwrap();
            let notifier = RecordingNotifier::default();
            let mut popup = ProcessPopup::new(
                "/bin/sh".into(),
                vec![script.into_os_string()],
                Box::new(notifier.clone()),
            );
            for name in names {
                popup.show(message(name));
            }
            popup.finish();
            let read = |f: &str| std::fs::read_to_string(tmp.path().join(f)).unwrap_or_default();
            let lines = read("lines").lines().map(str::to_owned).collect();
            let notified = notifier.0.lock().unwrap().clone();
            (read("starts").lines().count(), lines, notified)
        }

        fn names(lines: &[String]) -> Vec<String> {
            lines
                .iter()
                .map(|l| match serde_json::from_str(l).unwrap() {
                    PopupMessage::Connection { name, .. } => name,
                })
                .collect()
        }

        #[test]
        fn updates_go_to_the_running_process() {
            let (starts, lines, notified) = run("while take; do echo ok; done", &["a", "-b\nc", "d"]);
            assert_eq!(starts, 1);
            assert_eq!(names(&lines), ["a", "-b\nc", "d"]);
            assert!(notified.is_empty());
        }

        #[test]
        fn restarts_once_when_the_process_exits_without_showing() {
            // 2行目は受け取るだけで、返事をせずに終わる（終了と書き込みが重なった形）
            let (starts, lines, notified) = run("take; echo ok; take; exit 0", &["a", "b"]);
            assert_eq!(starts, 2);
            assert_eq!(names(&lines), ["a", "b", "b"]);
            assert!(notified.is_empty());
        }

        #[test]
        fn restarts_after_the_process_has_exited() {
            let (starts, lines, notified) = run("take; echo ok", &["a", "b"]);
            assert_eq!(starts, 2);
            assert_eq!(names(&lines).last().map(String::as_str), Some("b"));
            assert!(notified.is_empty());
        }

        #[test]
        fn exit_code_3_falls_back_to_a_notification() {
            let (starts, _, notified) = run("exit 3", &["a"]);
            assert_eq!(starts, 1);
            assert_eq!(notified, [("a を接続しました".to_owned(), String::new())]);
        }

        #[test]
        fn missing_binary_falls_back_to_a_notification() {
            let notifier = RecordingNotifier::default();
            let mut popup = ProcessPopup::new(
                "/nonexistent/atelier-popup".into(),
                Vec::new(),
                Box::new(notifier.clone()),
            );
            popup.show(message("a"));
            popup.finish();
            assert_eq!(notifier.0.lock().unwrap().len(), 1);
        }
    }
}
