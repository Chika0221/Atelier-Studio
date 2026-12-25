//! Windows の通知（`Shell_NotifyIconW` のバルーン。Windows 10 以降はトースト通知として出る）。
//!
//! 通知を出すにはタスクトレイのアイコンが要る。トレイ本体（`tray-icon`）からは出せないので、
//! 通知の間だけ自分のアイコンを置き、しばらくしたら消す。そのための専用スレッドを1本持つ
//! （アイコンの持ち主のウィンドウは、作ったスレッドが後始末する決まり）。

use std::sync::OnceLock;
use std::sync::mpsc::{self, Receiver, RecvTimeoutError, Sender};
use std::thread;
use std::time::Duration;

use ::windows::Win32::UI::Shell::{
    NIF_ICON, NIF_INFO, NIF_TIP, NIIF_INFO, NIM_ADD, NIM_DELETE, NIM_MODIFY, NOTIFY_ICON_MESSAGE,
    NOTIFYICONDATAW, Shell_NotifyIconW,
};
use ::windows::Win32::UI::WindowsAndMessaging::{IDI_APPLICATION, LoadIconW};

use super::PlatformError;
use super::win_logic::copy_truncated;
use super::windows::MessageWindow;

/// アイコンを残しておく時間。すぐ消すと通知も消えることがある。
const KEEP: Duration = Duration::from_secs(10);
/// 出せたかどうかの返事を待つ時間。
const REPLY_TIMEOUT: Duration = Duration::from_secs(5);
const ICON_ID: u32 = 1;

struct Request {
    title: String,
    text: String,
    reply: Option<Sender<bool>>,
}

/// 通知スレッドへの送り口。`OnceLock` は「最初の1回だけ作る」入れ物（Dart の `late final`）。
fn sender() -> &'static Sender<Request> {
    static SENDER: OnceLock<Sender<Request>> = OnceLock::new();
    SENDER.get_or_init(|| {
        let (tx, rx) = mpsc::channel();
        // 起動できなければ rx が捨てられ、送信が失敗するので呼び出し側で分かる
        if let Err(e) = thread::Builder::new()
            .name("notify".into())
            .spawn(move || run(&rx))
        {
            log::warn!("通知のスレッドを起動できません: {e}");
        }
        tx
    })
}

/// 通知を頼んで、すぐ戻る。
pub fn post(title: &str, text: &str) {
    let request = Request {
        title: title.into(),
        text: text.into(),
        reply: None,
    };
    if sender().send(request).is_err() {
        log::warn!("通知を出せません");
    }
}

/// 通知を出して、出せたかを確かめる。
pub fn show(title: &str, text: &str) -> Result<(), PlatformError> {
    let failed = || PlatformError::Failed("通知を出せません".into());
    let (tx, rx) = mpsc::channel();
    let request = Request {
        title: title.into(),
        text: text.into(),
        reply: Some(tx),
    };
    sender().send(request).map_err(|_| failed())?;
    match rx.recv_timeout(REPLY_TIMEOUT) {
        Ok(true) => Ok(()),
        _ => Err(failed()),
    }
}

fn run(rx: &Receiver<Request>) {
    // 表示中のアイコン。持ち主のウィンドウと組にして持つ
    let mut icon: Option<Balloon> = None;
    loop {
        let request = if icon.is_some() {
            rx.recv_timeout(KEEP)
        } else {
            rx.recv().map_err(|_| RecvTimeoutError::Disconnected)
        };
        match request {
            Ok(r) => {
                if icon.is_none() {
                    icon = Balloon::new();
                }
                let shown = icon.as_ref().is_some_and(|i| i.show(&r.title, &r.text));
                if !shown {
                    log::warn!("通知を出せません");
                    icon = None;
                }
                if let Some(reply) = r.reply {
                    let _ = reply.send(shown);
                }
            }
            Err(RecvTimeoutError::Timeout) => icon = None,
            Err(RecvTimeoutError::Disconnected) => break,
        }
    }
}

/// タスクトレイに置いた通知用のアイコン。drop で消す。
struct Balloon {
    window: MessageWindow,
}

impl Balloon {
    fn new() -> Option<Self> {
        let window = MessageWindow::new().ok()?;
        let balloon = Self { window };
        let mut data = balloon.data();
        // SAFETY: 引数は OS にある標準アイコンの指定だけ
        data.hIcon = unsafe { LoadIconW(None, IDI_APPLICATION) }.ok()?;
        data.uFlags = NIF_ICON | NIF_TIP;
        data.szTip = copy_truncated("Atelier");
        balloon.call(NIM_ADD, &data).then_some(balloon)
    }

    fn data(&self) -> NOTIFYICONDATAW {
        NOTIFYICONDATAW {
            cbSize: size_of::<NOTIFYICONDATAW>() as u32,
            hWnd: self.window.handle(),
            uID: ICON_ID,
            ..Default::default()
        }
    }

    fn call(&self, message: NOTIFY_ICON_MESSAGE, data: &NOTIFYICONDATAW) -> bool {
        // SAFETY: `data` は cbSize を設定した有効な構造体で、呼び出しの間だけ読まれる
        unsafe { Shell_NotifyIconW(message, data) }.as_bool()
    }

    fn show(&self, title: &str, text: &str) -> bool {
        let mut data = self.data();
        data.uFlags = NIF_INFO;
        data.dwInfoFlags = NIIF_INFO;
        data.szInfoTitle = copy_truncated(title);
        // 本文が空だと通知が出ないので、そのときは題名を本文にする
        data.szInfo = copy_truncated(if text.is_empty() { title } else { text });
        self.call(NIM_MODIFY, &data)
    }
}

impl Drop for Balloon {
    fn drop(&mut self) {
        let data = self.data();
        self.call(NIM_DELETE, &data);
    }
}
