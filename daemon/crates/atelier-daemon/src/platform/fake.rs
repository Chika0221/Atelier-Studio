//! テスト用の PlatformAdapter。呼ばれた操作を順に記録するだけで、デスクトップには何も入力しない。
//!
//! クリップボードは中に持った値で真似る。`Ctrl+C` が送られたら「選択中のテキスト」（[`FakeState::selection`]）を
//! クリップボードに入れ、`Ctrl+V` が送られたらその時のクリップボードを [`FakeState::pasted`] に記録する。

use std::sync::{Arc, Mutex};
use std::time::Duration;

use atelier_core::macros::{MediaCommand, USAGE_C, USAGE_LCTRL, USAGE_V};
use atelier_ipc::message::ErrorBody;

use super::audio::{AudioBackend, AudioStream, OnChange, WatchGuard};
use super::{Clipboard, CommandKind, CommandOutput, CommandSpec, LocalTime, PlatformAdapter, PlatformError};

/// 記録した操作。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Call {
    Keys(Vec<u8>),
    ReadClipboard,
    WriteClipboard(Option<Clipboard>),
    OpenApp(String),
    OpenUrl(String),
    Media(MediaCommand),
    Run {
        kind: CommandKind,
        env: Vec<(String, String)>,
        stdin: Option<Vec<u8>>,
        timeout: Duration,
    },
    Notify(String, String),
    Sleep(Duration),
}

/// コマンドの結果を決める関数。
pub type RunFn = Box<dyn FnMut(&CommandSpec) -> Result<CommandOutput, PlatformError> + Send>;

pub struct FakeState {
    pub calls: Vec<Call>,
    pub clipboard: Option<Clipboard>,
    /// 選択中のテキスト（`Ctrl+C` でクリップボードに入る）。
    pub selection: Option<String>,
    /// `Ctrl+V` の時点のクリップボード。
    pub pasted: Vec<Clipboard>,
    /// キー送信を失敗させる。
    pub keys_error: Option<PlatformError>,
    /// 差し込みに使う固定の時計。
    pub now: LocalTime,
    pub run: RunFn,
}

impl Default for FakeState {
    fn default() -> Self {
        Self {
            calls: Vec::new(),
            clipboard: None,
            selection: None,
            pasted: Vec::new(),
            keys_error: None,
            now: LocalTime::parse("2026-01-02 03:04").expect("固定の時刻"),
            // 既定は「成功して何も出さない」
            run: Box::new(|_| {
                Ok(CommandOutput {
                    code: Some(0),
                    stdout: Vec::new(),
                })
            }),
        }
    }
}

/// `Arc<Mutex<…>>` で状態を共有するので、テストはマクロ実行スレッドに渡した後も中を覗ける。
#[derive(Clone, Default)]
pub struct FakePlatform(pub Arc<Mutex<FakeState>>);

impl FakePlatform {
    pub fn state(&self) -> std::sync::MutexGuard<'_, FakeState> {
        self.0.lock().unwrap()
    }
}

impl PlatformAdapter for FakePlatform {
    fn send_chord(&mut self, usages: &[u8]) -> Result<(), PlatformError> {
        let mut st = self.state();
        st.calls.push(Call::Keys(usages.to_vec()));
        if let Some(e) = st.keys_error.clone() {
            return Err(e);
        }
        if usages == [USAGE_LCTRL, USAGE_C] {
            if let Some(sel) = st.selection.clone() {
                st.clipboard = Some(Clipboard::text(&sel));
            }
        } else if usages == [USAGE_LCTRL, USAGE_V]
            && let Some(c) = st.clipboard.clone()
        {
            st.pasted.push(c);
        }
        Ok(())
    }

    fn read_clipboard(&mut self) -> Result<Option<Clipboard>, PlatformError> {
        let mut st = self.state();
        st.calls.push(Call::ReadClipboard);
        Ok(st.clipboard.clone())
    }

    fn write_clipboard(&mut self, content: Option<&Clipboard>) -> Result<(), PlatformError> {
        let mut st = self.state();
        st.calls.push(Call::WriteClipboard(content.cloned()));
        st.clipboard = content.cloned();
        Ok(())
    }

    fn open_app(&mut self, app: &str) -> Result<(), PlatformError> {
        self.state().calls.push(Call::OpenApp(app.into()));
        Ok(())
    }

    fn open_url(&mut self, url: &str) -> Result<(), PlatformError> {
        self.state().calls.push(Call::OpenUrl(url.into()));
        Ok(())
    }

    fn media_key(&mut self, command: MediaCommand) -> Result<(), PlatformError> {
        self.state().calls.push(Call::Media(command));
        Ok(())
    }

    fn local_time(&mut self) -> Result<LocalTime, PlatformError> {
        Ok(self.state().now.clone())
    }

    fn run(&mut self, spec: &CommandSpec) -> Result<CommandOutput, PlatformError> {
        let mut st = self.state();
        st.calls.push(Call::Run {
            kind: spec.kind.clone(),
            env: spec.env.clone(),
            stdin: spec.stdin.clone(),
            timeout: spec.timeout,
        });
        (st.run)(spec)
    }

    fn notify(&mut self, title: &str, text: &str) -> Result<(), PlatformError> {
        self.state().calls.push(Call::Notify(title.into(), text.into()));
        Ok(())
    }

    fn sleep(&mut self, d: Duration) {
        self.state().calls.push(Call::Sleep(d));
    }
}

/// テスト用の AudioBackend。音は鳴らさず、中の一覧を書き換えるだけ。
#[derive(Default)]
pub struct FakeAudioState {
    pub streams: Vec<AudioStream>,
    /// 呼ばれた書き込み（`(番号, 内容)`）。
    pub writes: Vec<(u32, String)>,
    /// 一覧の失敗。
    pub error: Option<ErrorBody>,
    /// 一覧にかける時間。
    pub delay: Duration,
    /// 監視の通知口（テストから「外で変わった」を起こす）。
    pub on_change: Option<OnChange>,
}

#[derive(Clone, Default)]
pub struct FakeAudio(pub Arc<Mutex<FakeAudioState>>);

impl FakeAudio {
    fn edit(&mut self, index: u32, what: String, f: impl FnOnce(&mut AudioStream)) -> Result<(), ErrorBody> {
        let mut st = self.0.lock().unwrap();
        st.writes.push((index, what));
        if let Some(s) = st.streams.iter_mut().find(|s| s.index == index) {
            f(s);
        }
        Ok(())
    }
}

impl AudioBackend for FakeAudio {
    fn streams(&mut self) -> Result<Vec<AudioStream>, ErrorBody> {
        let delay = self.0.lock().unwrap().delay;
        std::thread::sleep(delay);
        let st = self.0.lock().unwrap();
        match &st.error {
            Some(e) => Err(e.clone()),
            None => Ok(st.streams.clone()),
        }
    }
    fn set_volume(&mut self, index: u32, percent: u32) -> Result<(), ErrorBody> {
        self.edit(index, format!("volume {percent}"), |s| {
            s.volumes.iter_mut().for_each(|v| *v = percent)
        })
    }
    fn set_mute(&mut self, index: u32, muted: bool) -> Result<(), ErrorBody> {
        self.edit(index, format!("mute {muted}"), |s| s.muted = muted)
    }
    fn watch(&mut self, on_change: OnChange) -> Option<WatchGuard> {
        self.0.lock().unwrap().on_change = Some(on_change);
        None
    }
}
