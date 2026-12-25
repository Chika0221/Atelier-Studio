//! Windows の実装。**Windows の実機では未確認**（docs/windows-check.md）。
//!
//! | 操作 | 方法 |
//! | --- | --- |
//! | キー送信・メディアキー | `SendInput`（対応表は [`super::win_keys`]） |
//! | クリップボード | Win32 のクリップボード（テキストは `CF_UNICODETEXT`） |
//! | 通知 | `Shell_NotifyIconW`（[`super::windows_notify`]） |
//! | アプリ起動・URL | `ShellExecuteW` |
//! | コマンド | PowerShell（[`super::windows_process`]） |
//! | ローカル時刻 | `GetLocalTime` |
//!
//! `unsafe` は「コンパイラが安全を確かめられないので、人が条件を守る」印。Win32 の呼び出しはすべてこれになる。

use std::process::Command;
use std::thread;
use std::time::Duration;

use ::windows::Win32::Foundation::{GlobalFree, HANDLE, HGLOBAL, HWND};
use ::windows::Win32::System::Com::{COINIT_APARTMENTTHREADED, COINIT_DISABLE_OLE1DDE};
use ::windows::Win32::System::DataExchange::{
    CloseClipboard, CountClipboardFormats, EmptyClipboard, GetClipboardData, IsClipboardFormatAvailable,
    OpenClipboard, SetClipboardData,
};
use ::windows::Win32::System::Memory::{GMEM_MOVEABLE, GlobalAlloc, GlobalLock, GlobalSize, GlobalUnlock};
use ::windows::Win32::System::SystemInformation::GetLocalTime;
use ::windows::Win32::UI::Input::KeyboardAndMouse::{
    INPUT, INPUT_0, INPUT_KEYBOARD, KEYBD_EVENT_FLAGS, KEYBDINPUT, KEYEVENTF_EXTENDEDKEY, KEYEVENTF_KEYUP,
    KEYEVENTF_SCANCODE, SendInput, VIRTUAL_KEY,
};
use ::windows::Win32::UI::Shell::ShellExecuteW;
use ::windows::Win32::UI::WindowsAndMessaging::{
    CreateWindowExW, DestroyWindow, HWND_MESSAGE, SW_SHOWNORMAL, WINDOW_EX_STYLE, WINDOW_STYLE,
};
use ::windows::core::{PCWSTR, w};
use atelier_core::macros::MediaCommand;

use super::win_keys::{Stroke, media_stroke, usage_to_stroke};
use super::win_logic::{
    CF_UNICODETEXT, format_local_time, is_valid_app, pick_format, powershell_script, raw_format, raw_mime,
    strip_bom, utf8_from_utf16_bytes, utf16_bytes,
};
use super::windows_com::ComGuard;
use super::{
    Clipboard, CommandKind, CommandOutput, CommandSpec, LocalTime, PlatformAdapter, PlatformError,
    windows_notify, windows_process,
};

/// キーを1つ押す・離すごとの間隔。
const KEY_GAP: Duration = Duration::from_millis(8);
/// 他のアプリがクリップボードを開いているときの再試行。
const CLIPBOARD_TRIES: u32 = 10;
const CLIPBOARD_RETRY: Duration = Duration::from_millis(20);

#[derive(Default)]
pub struct WindowsPlatform;

fn failed(what: &str, e: &::windows::core::Error) -> PlatformError {
    PlatformError::Failed(format!("{what}: {}", e.message()))
}

fn wide(s: &str) -> Vec<u16> {
    s.encode_utf16().chain([0]).collect()
}

/// 画面に出ない、メッセージ専用のウィンドウ。クリップボードと通知の「持ち主」にする。drop で閉じる。
///
/// 作ったスレッドでしか閉じられない（`HWND` は別スレッドへ渡せない型なので、間違えるとコンパイルできない）。
pub(super) struct MessageWindow(HWND);

impl MessageWindow {
    pub(super) fn new() -> Result<Self, PlatformError> {
        // SAFETY: 文字列は NUL 終端の定数。親を HWND_MESSAGE にして、標準の STATIC クラスで作るだけ
        let hwnd = unsafe {
            CreateWindowExW(
                WINDOW_EX_STYLE(0),
                w!("STATIC"),
                w!("Atelier"),
                WINDOW_STYLE(0),
                0,
                0,
                0,
                0,
                Some(HWND_MESSAGE),
                None,
                None,
                None,
            )
        };
        hwnd.map(Self).map_err(|e| failed("ウィンドウを作れません", &e))
    }

    pub(super) fn handle(&self) -> HWND {
        self.0
    }
}

impl Drop for MessageWindow {
    fn drop(&mut self) {
        // SAFETY: このスレッドで作ったウィンドウを1回だけ閉じる
        let _ = unsafe { DestroyWindow(self.0) };
    }
}

/// 開いているクリップボード。drop で閉じる（途中で `?` で抜けても閉じ忘れない）。
struct OpenedClipboard {
    // Drop は「この型の drop（閉じる）→ 中の値（ウィンドウを壊す）」の順に動く
    _owner: MessageWindow,
}

impl OpenedClipboard {
    fn open() -> Result<Self, PlatformError> {
        let owner = MessageWindow::new()?;
        let mut tries = 0;
        loop {
            // SAFETY: 持ち主は今作った有効なウィンドウ。開けたら Drop で必ず閉じる
            match unsafe { OpenClipboard(Some(owner.handle())) } {
                Ok(()) => return Ok(Self { _owner: owner }),
                Err(e) if tries >= CLIPBOARD_TRIES => {
                    return Err(failed("クリップボードを開けません（他のアプリが使用中）", &e));
                }
                Err(_) => {
                    tries += 1;
                    thread::sleep(CLIPBOARD_RETRY);
                }
            }
        }
    }

    /// 指定の形式の中身を写し取る。`format` は `HGLOBAL` を持つ形式だけを渡すこと。
    fn read(&self, format: u32) -> Result<Vec<u8>, PlatformError> {
        let what = "クリップボードを読めません";
        // SAFETY: クリップボードは開いている（&self がある）
        let handle = unsafe { GetClipboardData(format) }.map_err(|e| failed(what, &e))?;
        // このハンドルはクリップボードの持ち物なので、解放しない
        let memory = HGLOBAL(handle.0);
        // SAFETY: `format` は HGLOBAL の形式。ロックできた間だけ、確保サイズの範囲を読んで写す
        unsafe {
            let size = GlobalSize(memory);
            let ptr = GlobalLock(memory).cast::<u8>();
            if ptr.is_null() || size == 0 {
                return Err(PlatformError::Failed(what.into()));
            }
            let data = std::slice::from_raw_parts(ptr, size).to_vec();
            // ロック数が 0 になると Err が返るが、失敗ではない
            let _ = GlobalUnlock(memory);
            Ok(data)
        }
    }
}

impl Drop for OpenedClipboard {
    fn drop(&mut self) {
        // SAFETY: open に成功したクリップボードを1回だけ閉じる
        let _ = unsafe { CloseClipboard() };
    }
}

/// クリップボードに渡すためのメモリ。渡せなかったら drop で解放する。
struct GlobalMemory(HGLOBAL);

impl GlobalMemory {
    fn copy_of(data: &[u8]) -> Result<Self, PlatformError> {
        let what = "クリップボード用のメモリを確保できません";
        // SAFETY: 1 バイト以上を確保し、ロックできた場合だけ確保した範囲内に写す
        unsafe {
            let memory = Self(GlobalAlloc(GMEM_MOVEABLE, data.len().max(1)).map_err(|e| failed(what, &e))?);
            let ptr = GlobalLock(memory.0).cast::<u8>();
            if ptr.is_null() {
                return Err(PlatformError::Failed(what.into()));
            }
            std::ptr::copy_nonoverlapping(data.as_ptr(), ptr, data.len());
            let _ = GlobalUnlock(memory.0);
            Ok(memory)
        }
    }

    /// クリップボードに渡す。成功したら持ち主は OS になる。
    fn give_to_clipboard(self, format: u32, _opened: &OpenedClipboard) -> Result<(), PlatformError> {
        // SAFETY: クリップボードは開いて空にした後。メモリは GMEM_MOVEABLE で確保してロックを解いてある
        unsafe { SetClipboardData(format, Some(HANDLE(self.0.0))) }
            .map_err(|e| failed("クリップボードに書けません", &e))?;
        // 渡せたので、Drop（解放）を呼ばせずに手放す
        std::mem::forget(self);
        Ok(())
    }
}

impl Drop for GlobalMemory {
    fn drop(&mut self) {
        // SAFETY: まだ自分が持ち主のメモリを1回だけ解放する
        let _ = unsafe { GlobalFree(Some(self.0)) };
    }
}

/// キー1つ分の入力を送る。
fn send_key(stroke: Stroke, down: bool) -> Result<(), PlatformError> {
    let (vk, scan, mut flags) = match stroke {
        Stroke::Scan { code, extended } => (0, code, extended_flag(extended) | KEYEVENTF_SCANCODE),
        Stroke::Virtual { vk, extended } => (vk, 0, extended_flag(extended)),
    };
    if !down {
        flags |= KEYEVENTF_KEYUP;
    }
    let input = INPUT {
        r#type: INPUT_KEYBOARD,
        Anonymous: INPUT_0 {
            ki: KEYBDINPUT {
                wVk: VIRTUAL_KEY(vk),
                wScan: scan,
                dwFlags: flags,
                time: 0,
                dwExtraInfo: 0,
            },
        },
    };
    // SAFETY: 有効な INPUT 1個の配列と、その1個分の大きさを渡す
    let sent = unsafe { SendInput(&[input], size_of::<INPUT>() as i32) };
    if sent != 1 {
        return Err(PlatformError::PermissionDenied(
            "キーを送れません。管理者として実行中のウィンドウには送れません（画面ロック中も同じです）".into(),
        ));
    }
    Ok(())
}

fn extended_flag(extended: bool) -> KEYBD_EVENT_FLAGS {
    if extended {
        KEYEVENTF_EXTENDEDKEY
    } else {
        KEYBD_EVENT_FLAGS(0)
    }
}

/// 順に押し、逆順に離す。途中で失敗しても、押したキーは必ず離す。
fn emit_chord(strokes: &[Stroke]) -> Result<(), PlatformError> {
    let mut result = Ok(());
    let mut pressed = Vec::new();
    for &s in strokes {
        if let Err(e) = send_key(s, true) {
            result = Err(e);
            break;
        }
        pressed.push(s);
        thread::sleep(KEY_GAP);
    }
    for &s in pressed.iter().rev() {
        if let Err(e) = send_key(s, false)
            && result.is_ok()
        {
            result = Err(e);
        }
        thread::sleep(KEY_GAP);
    }
    result
}

/// `ShellExecuteW` の "open"。`target` は1個の値として渡る（コマンドラインやシェルの文字列にはならない）。
fn shell_open(target: &str) -> Result<(), isize> {
    // 拡張機能を経由して開くことがあるので、COM を初期化しておく
    let _com = ComGuard::new(COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
    let target = wide(target);
    // SAFETY: 文字列は NUL 終端で、呼び出しの間は生きている
    let result = unsafe {
        ShellExecuteW(
            None,
            w!("open"),
            PCWSTR(target.as_ptr()),
            PCWSTR::null(),
            PCWSTR::null(),
            SW_SHOWNORMAL,
        )
    };
    // 戻り値が 32 より大きければ成功（古い API の決まり）
    let code = result.0 as isize;
    if code > 32 { Ok(()) } else { Err(code) }
}

impl PlatformAdapter for WindowsPlatform {
    fn send_chord(&mut self, usages: &[u8]) -> Result<(), PlatformError> {
        // 先に全部変換する（途中に送れないキーがあれば、何も押さない）
        let strokes = usages
            .iter()
            .map(|u| {
                usage_to_stroke(*u)
                    .ok_or_else(|| PlatformError::Failed(format!("送れないキーです（usage 0x{u:02X}）")))
            })
            .collect::<Result<Vec<_>, _>>()?;
        emit_chord(&strokes)
    }

    fn read_clipboard(&mut self) -> Result<Option<Clipboard>, PlatformError> {
        let clipboard = OpenedClipboard::open()?;
        // SAFETY: 引数の無い問い合わせ
        if unsafe { CountClipboardFormats() } == 0 {
            return Ok(None);
        }
        // SAFETY: 形式の番号を渡して有無を聞くだけ
        let Some(format) = pick_format(|f| unsafe { IsClipboardFormatAvailable(f) }.is_ok()) else {
            // None（空）を返すと、後で空にして元の内容が消える。失敗にして何も書き換えさせない
            return Err(PlatformError::Failed(
                "クリップボードに退避できない種類の内容があるので、実行を中止しました".into(),
            ));
        };
        let data = clipboard.read(format)?;
        Ok(Some(if format == CF_UNICODETEXT {
            Clipboard::text(&utf8_from_utf16_bytes(&data))
        } else {
            Clipboard {
                mime: raw_mime(format),
                data,
            }
        }))
    }

    fn write_clipboard(&mut self, content: Option<&Clipboard>) -> Result<(), PlatformError> {
        // 空にする前にメモリを用意する（確保に失敗しても元の内容は残る）
        let prepared = match content {
            None => None,
            Some(c) => {
                let (format, data) = match raw_format(&c.mime) {
                    Some(format) => (format, c.data.clone()),
                    None => {
                        let text = std::str::from_utf8(&c.data).map_err(|_| {
                            PlatformError::Failed("クリップボードに書けないデータです".into())
                        })?;
                        (CF_UNICODETEXT, utf16_bytes(text))
                    }
                };
                Some((format, GlobalMemory::copy_of(&data)?))
            }
        };
        let clipboard = OpenedClipboard::open()?;
        // SAFETY: 自分のウィンドウを持ち主にして開いている
        unsafe { EmptyClipboard() }.map_err(|e| failed("クリップボードを空にできません", &e))?;
        match prepared {
            Some((format, memory)) => memory.give_to_clipboard(format, &clipboard),
            None => Ok(()),
        }
    }

    fn open_app(&mut self, app: &str) -> Result<(), PlatformError> {
        if !is_valid_app(app) {
            return Err(PlatformError::NotFound(format!(
                "アプリ {app} は起動できません（アプリ名か、実行ファイルの絶対パスを指定してください）"
            )));
        }
        shell_open(app).map_err(|code| match code {
            // ERROR_FILE_NOT_FOUND / ERROR_PATH_NOT_FOUND
            2 | 3 => PlatformError::NotFound(format!("アプリ {app} が見つかりません")),
            5 => PlatformError::PermissionDenied(format!("アプリ {app} を起動する権限がありません")),
            _ => PlatformError::Failed(format!("アプリ {app} を起動できません（コード {code}）")),
        })
    }

    fn open_url(&mut self, url: &str) -> Result<(), PlatformError> {
        // URL はエラー文にも入れない
        shell_open(url).map_err(|code| PlatformError::Failed(format!("URL を開けません（コード {code}）")))
    }

    fn media_key(&mut self, command: MediaCommand) -> Result<(), PlatformError> {
        emit_chord(&[media_stroke(command)])
    }

    fn local_time(&mut self) -> Result<LocalTime, PlatformError> {
        // SAFETY: 引数が無く、値を返すだけ
        let t = unsafe { GetLocalTime() };
        Ok(format_local_time(t.wYear, t.wMonth, t.wDay, t.wHour, t.wMinute))
    }

    fn run(&mut self, spec: &CommandSpec) -> Result<CommandOutput, PlatformError> {
        let mut cmd = Command::new("powershell.exe");
        cmd.args(["-NoLogo", "-NoProfile", "-NonInteractive"]);
        match &spec.kind {
            CommandKind::Shell(line) => {
                cmd.arg("-Command").arg(powershell_script(line));
            }
            CommandKind::Script(path) => {
                // 既定の実行ポリシー（Restricted）では .ps1 が動かない。Bypass はこのプロセスだけに効き、
                // PC の設定は変えない。スクリプトはデーモンが承認ハッシュを照合したものだけが来る。
                // 組織のグループポリシーで決められている場合はそちらが勝つ
                cmd.args(["-ExecutionPolicy", "Bypass", "-File"]).arg(path);
            }
        }
        if let Some(dir) = &spec.cwd {
            cmd.current_dir(dir);
        }
        cmd.envs(spec.env.iter().map(|(k, v)| (k.as_str(), v.as_str())));
        let mut out = windows_process::run(
            cmd,
            "powershell",
            spec.stdin.as_deref(),
            spec.capture_stdout,
            spec.timeout,
        )?;
        out.stdout = strip_bom(out.stdout);
        Ok(out)
    }

    fn notify(&mut self, title: &str, text: &str) -> Result<(), PlatformError> {
        windows_notify::show(title, text)
    }
}
