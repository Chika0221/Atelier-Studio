//! OS 差分（docs/specification.md §4 の PlatformAdapter）。今はマクロの実行に要るものだけ。
//!
//! 本来は `atelier-platform` crate に置く予定（docs/directory-structure.md §3.2）。診断（`diagnostics.rs`）と
//! 同じく、今は crate を作らずに `mod` で区切りだけ作っている。
//!
//! - Linux: [`linux::LinuxPlatform`]（`/dev/uinput`・`wl-copy` / `wl-paste`・`notify-send`・`sh`）
//! - Windows: `windows::WindowsPlatform`（`SendInput`・Win32 クリップボード・PowerShell。**実機では未確認**）
//! - それ以外: [`UnsupportedPlatform`]（すべて `Unsupported` を返す仮実装）
//! - テスト: [`fake::FakePlatform`]（呼ばれた順に記録するだけ。デスクトップには何も入力しない）
//!
//! アプリ別音量は別の trait [`audio::AudioBackend`]（マクロと違うスレッドで使うため）。

use std::path::PathBuf;
use std::time::Duration;

use atelier_core::macros::MediaCommand;

pub mod audio;
#[cfg(test)]
pub mod fake;
#[cfg(target_os = "linux")]
pub mod linux;
#[cfg(target_os = "linux")]
pub mod linux_audio;
// 使うのは Windows だけだが、OS を呼ばないので Linux のテストでも動かす
#[cfg(any(windows, test))]
pub mod presence_poll;
#[cfg(unix)]
pub mod process;
// Windows 版のうち OS を呼ばない部分は、Linux のテストでも動かす
#[cfg(any(windows, test))]
pub mod win_keys;
#[cfg(any(windows, test))]
pub mod win_logic;
#[cfg(windows)]
pub mod windows;
#[cfg(windows)]
pub mod windows_audio;
#[cfg(windows)]
pub mod windows_com;
#[cfg(windows)]
pub mod windows_notify;
#[cfg(windows)]
pub mod windows_process;

/// クリップボードの中身（1種類ぶん）。**ログ・イベントに出さないこと**（上位 G9）。
#[derive(Clone, PartialEq, Eq)]
pub struct Clipboard {
    /// MIME タイプ（`text/plain;charset=utf-8` など）。
    pub mime: String,
    pub data: Vec<u8>,
}

impl Clipboard {
    pub const TEXT_MIME: &str = "text/plain;charset=utf-8";

    pub fn text(s: &str) -> Self {
        Self {
            mime: Self::TEXT_MIME.into(),
            data: s.as_bytes().to_vec(),
        }
    }

    /// テキストとして読める種類か。
    pub fn is_text(&self) -> bool {
        self.mime.starts_with("text/") || matches!(self.mime.as_str(), "UTF8_STRING" | "STRING" | "TEXT")
    }
}

/// 中身を出さない Debug（`{:?}` でうっかりログに出ないように）。
impl std::fmt::Debug for Clipboard {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "Clipboard({}, {} bytes)", self.mime, self.data.len())
    }
}

/// 何を実行するか。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum CommandKind {
    /// シェルの1行（Linux は `sh -c`、Windows は PowerShell の `-Command`）。
    Shell(String),
    /// スクリプトファイル（Linux は `sh <path>`、Windows は PowerShell の `-File`）。
    Script(PathBuf),
}

/// 外部コマンドの実行の指定。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CommandSpec {
    pub kind: CommandKind,
    pub cwd: Option<PathBuf>,
    /// 追加する環境変数（ユーザー定義アクションの引数など）。
    pub env: Vec<(String, String)>,
    /// stdin に渡すもの。`None` なら何も渡さない（/dev/null）。
    pub stdin: Option<Vec<u8>>,
    /// stdout を受け取るか。受け取らないなら捨てる。stderr は常に捨てる（ログにも出さない）。
    pub capture_stdout: bool,
    pub timeout: Duration,
}

/// 外部コマンドの結果。
pub struct CommandOutput {
    /// 終了コード。シグナルで終わったら `None`。
    pub code: Option<i32>,
    /// `capture_stdout` のときだけ中身がある。**ログ・イベントに出さないこと**。
    pub stdout: Vec<u8>,
}

/// OS 側の失敗。メッセージには**中身（テキスト・出力）を入れない**。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PlatformError {
    /// この OS ではまだ使えない。
    Unsupported(String),
    /// 権限が無い（`/dev/uinput` に書けないなど）。
    PermissionDenied(String),
    /// 要るコマンド・ファイルが無い。
    NotFound(String),
    /// その他の失敗。
    Failed(String),
    /// タイムアウトした（子プロセスは kill 済み）。
    Timeout(Duration),
}

impl std::fmt::Display for PlatformError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Unsupported(m) | Self::PermissionDenied(m) | Self::NotFound(m) | Self::Failed(m) => {
                f.write_str(m)
            }
            Self::Timeout(d) => write!(f, "{} ms でタイムアウトしたので止めました", d.as_millis()),
        }
    }
}

/// ローカル時刻（差し込みの `{date}` / `{time}`）。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LocalTime {
    /// `YYYY-MM-DD`
    pub date: String,
    /// `HH:MM`
    pub time: String,
}

impl LocalTime {
    /// `YYYY-MM-DD HH:MM`（`date` コマンドの出力）を読む。
    #[cfg_attr(not(target_os = "linux"), allow(dead_code))]
    pub fn parse(s: &str) -> Option<Self> {
        let s = s.trim_end();
        let shape_ok = s.len() == 16
            && s.bytes().enumerate().all(|(i, c)| match i {
                4 | 7 => c == b'-',
                10 => c == b' ',
                13 => c == b':',
                _ => c.is_ascii_digit(),
            });
        shape_ok.then(|| Self {
            date: s[..10].into(),
            time: s[11..].into(),
        })
    }
}

/// マクロの実行に要る OS の操作。
///
/// `Send` は「別スレッドへ move してよい」という印（Dart の Isolate に渡せる値に近い）。
/// マクロは実行用のスレッドで動くので、この trait の実装はそのスレッドへ渡せる必要がある。
pub trait PlatformAdapter: Send {
    /// 同時押し。`usages`（USB HID usage）の順に押し、逆順に離す。
    fn send_chord(&mut self, usages: &[u8]) -> Result<(), PlatformError>;
    /// クリップボードを読む。空なら `None`。
    fn read_clipboard(&mut self) -> Result<Option<Clipboard>, PlatformError>;
    /// クリップボードに書く。`None` なら空にする。
    fn write_clipboard(&mut self, content: Option<&Clipboard>) -> Result<(), PlatformError>;
    /// アプリを起動する（終了は待たない）。
    fn open_app(&mut self, app: &str) -> Result<(), PlatformError>;
    /// URL を既定のアプリで開く（終了は待たない）。`url` は検証済み。**ログに出さないこと**。
    fn open_url(&mut self, url: &str) -> Result<(), PlatformError>;
    /// メディア・音量キーを1回送る。
    fn media_key(&mut self, command: MediaCommand) -> Result<(), PlatformError>;
    /// 今のローカル時刻。
    fn local_time(&mut self) -> Result<LocalTime, PlatformError>;
    /// 外部コマンドを実行し、終了（かタイムアウト）まで待つ。
    fn run(&mut self, spec: &CommandSpec) -> Result<CommandOutput, PlatformError>;
    /// デスクトップ通知。
    fn notify(&mut self, title: &str, text: &str) -> Result<(), PlatformError>;
    /// 待つ（テストの偽物は記録だけして待たない）。
    fn sleep(&mut self, d: Duration) {
        std::thread::sleep(d);
    }
}

/// この OS 用の実装。
pub fn default_adapter() -> Box<dyn PlatformAdapter> {
    #[cfg(target_os = "linux")]
    {
        Box::new(linux::LinuxPlatform::default())
    }
    // このモジュールの `windows`（クレートではない）なので `self::` を付ける
    #[cfg(windows)]
    {
        Box::new(self::windows::WindowsPlatform)
    }
    #[cfg(not(any(target_os = "linux", windows)))]
    {
        Box::new(UnsupportedPlatform)
    }
}

/// まだ実装していない OS 用。すべて `Unsupported` を返す。
#[cfg_attr(any(target_os = "linux", windows), allow(dead_code))]
pub struct UnsupportedPlatform;

#[cfg_attr(any(target_os = "linux", windows), allow(dead_code))]
fn unsupported<T>() -> Result<T, PlatformError> {
    Err(PlatformError::Unsupported(
        "この OS ではマクロの実行にまだ対応していません".into(),
    ))
}

impl PlatformAdapter for UnsupportedPlatform {
    fn send_chord(&mut self, _: &[u8]) -> Result<(), PlatformError> {
        unsupported()
    }
    fn read_clipboard(&mut self) -> Result<Option<Clipboard>, PlatformError> {
        unsupported()
    }
    fn write_clipboard(&mut self, _: Option<&Clipboard>) -> Result<(), PlatformError> {
        unsupported()
    }
    fn open_app(&mut self, _: &str) -> Result<(), PlatformError> {
        unsupported()
    }
    fn open_url(&mut self, _: &str) -> Result<(), PlatformError> {
        unsupported()
    }
    fn media_key(&mut self, _: MediaCommand) -> Result<(), PlatformError> {
        unsupported()
    }
    fn local_time(&mut self) -> Result<LocalTime, PlatformError> {
        unsupported()
    }
    fn run(&mut self, _: &CommandSpec) -> Result<CommandOutput, PlatformError> {
        unsupported()
    }
    fn notify(&mut self, _: &str, _: &str) -> Result<(), PlatformError> {
        unsupported()
    }
}

/// このOSで使うスクリプト（ActionFile の `run`）を選ぶ。
pub fn script_for_this_os(run: &atelier_core::macros::RunSpec) -> Option<&str> {
    if cfg!(target_os = "windows") {
        run.windows.as_deref()
    } else {
        run.linux.as_deref()
    }
}
