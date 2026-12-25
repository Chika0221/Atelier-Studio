//! アプリ別音量の OS 差分。
//!
//! - Linux: [`super::linux_audio::PactlAudio`]（`pactl`）
//! - Windows: `windows_audio::WindowsAudio`（Core Audio。**実機では未確認**）
//! - それ以外: [`UnsupportedAudio`]
//! - テスト: [`super::fake::FakeAudio`]

use std::any::Any;

use atelier_ipc::message::{ErrorBody, ErrorCode};
use atelier_ipc::server::Broadcaster;

/// 再生1本（PulseAudio の sink-input。Windows ではオーディオセッション）。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AudioStream {
    pub index: u32,
    /// `application.process.binary`
    pub binary: Option<String>,
    /// `application.name`
    pub app_name: Option<String>,
    /// `media.name`
    pub media_name: Option<String>,
    /// チャンネルごとの音量（%）。
    pub volumes: Vec<u32>,
    pub muted: bool,
}

/// 変化があったときに呼ぶ関数。別のスレッドから呼ばれるので `Send`。
pub type OnChange = Box<dyn Fn() + Send>;

/// 監視を続けている印。drop すると監視（と子プロセス）を止める。
pub type WatchGuard = Box<dyn Any + Send>;

/// 音声の操作。音声用のスレッドに move して使うので `Send` が要る。
pub trait AudioBackend: Send {
    fn streams(&mut self) -> Result<Vec<AudioStream>, ErrorBody>;
    /// 全チャンネルを `percent` にする。
    fn set_volume(&mut self, index: u32, percent: u32) -> Result<(), ErrorBody>;
    fn set_mute(&mut self, index: u32, muted: bool) -> Result<(), ErrorBody>;
    /// 外部での変化の監視を始める。
    fn watch(&mut self, on_change: OnChange) -> Option<WatchGuard>;
}

/// この OS 用の実装。
///
/// `broadcaster` は Windows の監視が「接続がある間だけ」読み直すために使う。
#[cfg_attr(not(windows), allow(unused_variables))]
pub fn default_backend(broadcaster: &Broadcaster) -> Box<dyn AudioBackend> {
    #[cfg(target_os = "linux")]
    {
        Box::new(super::linux_audio::PactlAudio)
    }
    #[cfg(windows)]
    {
        Box::new(super::windows_audio::WindowsAudio::new(broadcaster.clone()))
    }
    #[cfg(not(any(target_os = "linux", windows)))]
    {
        Box::new(UnsupportedAudio)
    }
}

/// まだ実装していない OS 用。
#[cfg_attr(any(target_os = "linux", windows), allow(dead_code))]
pub struct UnsupportedAudio;

#[cfg_attr(any(target_os = "linux", windows), allow(dead_code))]
fn unsupported<T>() -> Result<T, ErrorBody> {
    Err(ErrorBody::new(
        ErrorCode::Unsupported,
        "この OS ではアプリ別音量にまだ対応していません",
    ))
}

impl AudioBackend for UnsupportedAudio {
    fn streams(&mut self) -> Result<Vec<AudioStream>, ErrorBody> {
        unsupported()
    }
    fn set_volume(&mut self, _: u32, _: u32) -> Result<(), ErrorBody> {
        unsupported()
    }
    fn set_mute(&mut self, _: u32, _: bool) -> Result<(), ErrorBody> {
        unsupported()
    }
    fn watch(&mut self, _: OnChange) -> Option<WatchGuard> {
        None
    }
}
