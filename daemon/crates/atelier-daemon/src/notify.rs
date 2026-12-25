//! デスクトップ通知（承認待ちを知らせる）。
//!
//! `Notifier` は trait（Dart の abstract class に近い）。本番は `notify-send` を呼ぶ [`NotifySend`]
//! （Windows は `WindowsNotify`）、
//! テストとデーモンの既定は何もしない [`NoNotify`]。**テストでデスクトップに通知を出さない**ための分離。

/// 通知を出す口。`Send` は「別スレッドへ move してよい」という印。
pub trait Notifier: Send {
    fn notify(&self, title: &str, body: &str);
}

/// 何もしない。
pub struct NoNotify;

impl Notifier for NoNotify {
    fn notify(&self, _: &str, _: &str) {}
}

/// Linux の `notify-send`。起動できなくても（コマンドが無い・通知デーモンが居ない）ログに残すだけ。
#[cfg(target_os = "linux")]
pub struct NotifySend;

#[cfg(target_os = "linux")]
impl Notifier for NotifySend {
    fn notify(&self, title: &str, body: &str) {
        let spawned = std::process::Command::new("notify-send")
            .args(["--app-name=Atelier", "--urgency=normal", "--", title, body])
            .stdin(std::process::Stdio::null())
            .stdout(std::process::Stdio::null())
            .stderr(std::process::Stdio::null())
            .spawn();
        match spawned {
            // 終了を待つ（待たないとゾンビプロセスが残る）。デーモン本体を止めないよう別スレッドで
            Ok(mut child) => {
                let _ = std::thread::Builder::new()
                    .name("notify-wait".into())
                    .spawn(move || {
                        let _ = child.wait();
                    });
            }
            Err(e) => log::warn!("notify-send を起動できません（通知は出ません）: {e}"),
        }
    }
}

/// Windows の通知（[`crate::platform::windows_notify`]）。専用スレッドに頼むだけで、状態機械は待たない。
#[cfg(windows)]
pub struct WindowsNotify;

#[cfg(windows)]
impl Notifier for WindowsNotify {
    fn notify(&self, title: &str, body: &str) {
        crate::platform::windows_notify::post(title, body);
    }
}

/// この OS の既定。Linux と Windows 以外は未実装なので何もしない。
pub fn default_notifier() -> Box<dyn Notifier> {
    #[cfg(target_os = "linux")]
    {
        Box::new(NotifySend)
    }
    #[cfg(windows)]
    {
        Box::new(WindowsNotify)
    }
    #[cfg(not(any(target_os = "linux", windows)))]
    {
        Box::new(NoNotify)
    }
}

/// 呼ばれた内容を記録する偽物（テスト用）。
#[cfg(test)]
#[derive(Clone, Default)]
pub struct RecordingNotifier(pub std::sync::Arc<std::sync::Mutex<Vec<(String, String)>>>);

#[cfg(test)]
impl Notifier for RecordingNotifier {
    fn notify(&self, title: &str, body: &str) {
        self.0.lock().unwrap().push((title.to_owned(), body.to_owned()));
    }
}
