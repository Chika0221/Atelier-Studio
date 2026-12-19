//! デーモンの状態機械の本体。
//!
//! HID を開くのはこのスレッドだけ（デバイスの所有者を1か所にする）。IPC スレッドから届いた要求を
//! 順に処理し、約2秒ごとにキーボードの抜き挿しを確かめる。
//!
//! 抜き挿しの検知は「HID の列挙を2秒ごとにやり直す」で済ませている。仕様 9 の「待機のためのポーリングを
//! 作らない」は HID の**読み取り**についての要件なので、列挙はその対象外と解釈した（未決事項として報告）。
//! 将来は udev モニタ（Linux）/ WM_DEVICECHANGE（Windows）に置き換えられる。
//!
//! トレイ（メインスレッドで回す予定。docs/directory-structure.md §3.3）は未実装。

use std::sync::mpsc::{Receiver, RecvTimeoutError};
use std::time::{Duration, Instant};

use atelier_hid::{HidBackend, HidError};
use atelier_ipc::message::{
    ErrorBody, ErrorCode, Event, KeyChanged, KeyboardState, KeyboardStatus, Request, Response, VialMode,
};
use atelier_ipc::server::{Broadcaster, Incoming};
use serde_json::Value;

use crate::diagnostics;
use crate::keyboard::{self, ConnectedKeyboard, Discovery};
use crate::keymap_service::{self, SetKeyError};
use crate::macros::MacroService;

/// 抜き挿しを確かめる間隔。
pub const RESCAN_INTERVAL: Duration = Duration::from_secs(2);

pub struct App {
    backend: Box<dyn HidBackend>,
    keyboard: Option<Box<ConnectedKeyboard>>,
    status: KeyboardStatus,
    broadcaster: Broadcaster,
    /// Vialモード（トレイから切り替える予定。今は常に false）。
    vial_mode: bool,
    /// 前回試した候補のパス。変わっていなければ（権限エラー以外は）試し直さない。
    last_candidates: Vec<String>,
    /// マクロ・ユーザー定義アクション（ipc.md §4.8〜§4.16）。無ければそれらの要求は `internal` を返す。
    macros: Option<MacroService>,
}

impl App {
    pub fn new(backend: Box<dyn HidBackend>, broadcaster: Broadcaster) -> Self {
        Self {
            backend,
            keyboard: None,
            status: KeyboardStatus {
                status: KeyboardState::NotFound,
                message: Some("まだ探していません".into()),
                keyboard: None,
            },
            broadcaster,
            vial_mode: false,
            last_candidates: Vec::new(),
            macros: None,
        }
    }

    /// マクロの処理を持たせる（main で設定ディレクトリと PlatformAdapter を渡して作る）。
    pub fn with_macros(mut self, macros: MacroService) -> Self {
        self.macros = Some(macros);
        self
    }

    /// `macro.test` を実行スレッドに渡す。応答は実行が終わってから `reply` で返る（このスレッドは待たない）。
    pub fn start_macro_test(&mut self, id: String, reply: crate::macros::exec::Reply) {
        match &self.macros {
            Some(m) => m.test(id, reply),
            None => reply(Err(ErrorBody::new(ErrorCode::Internal, "マクロは使えません"))),
        }
    }

    #[cfg(test)]
    pub fn status(&self) -> &KeyboardStatus {
        &self.status
    }

    /// 要求チャネルが閉じるまで回す。
    pub fn run(mut self, rx: Receiver<Incoming>) {
        self.rescan(true);
        let mut next_scan = Instant::now() + RESCAN_INTERVAL;
        loop {
            let wait = next_scan.saturating_duration_since(Instant::now());
            match rx.recv_timeout(wait) {
                // macro.test は実行に時間がかかるので、ここで待たずに実行スレッドへ渡す（§4.12）
                Ok(Incoming {
                    conn,
                    id,
                    request: Request::MacroTest(p),
                }) => self.start_macro_test(
                    p.id,
                    Box::new(move |outcome| conn.respond(Response { id, outcome })),
                ),
                Ok(inc) => {
                    let outcome = self.handle(inc.request);
                    inc.conn.respond(Response { id: inc.id, outcome });
                }
                Err(RecvTimeoutError::Timeout) => {}
                Err(RecvTimeoutError::Disconnected) => break,
            }
            if Instant::now() >= next_scan {
                self.rescan(false);
                next_scan = Instant::now() + RESCAN_INTERVAL;
            }
        }
    }

    fn set_status(&mut self, status: KeyboardStatus) {
        if status != self.status {
            log::info!(
                "キーボードの状態: {:?} {}",
                status.status,
                status.message.as_deref().unwrap_or("")
            );
            self.status = status;
            self.broadcaster
                .send(&Event::KeyboardChanged(self.status.clone()));
            self.broadcaster
                .send(&Event::DiagnosticsChanged(diagnostics::collect(&self.status)));
        }
    }

    /// 抜き挿しを確かめ、必要なら繋ぎ直す。`force` なら候補が変わっていなくても試す。
    pub fn rescan(&mut self, force: bool) {
        if self.vial_mode {
            return;
        }
        let paths: Vec<String> = match keyboard::candidates(self.backend.as_mut()) {
            Ok(list) => list.into_iter().map(|d| d.path).collect(),
            Err(e) => {
                log::warn!("HID の列挙に失敗: {e}");
                return;
            }
        };

        if let Some(kb) = &self.keyboard {
            if paths.contains(&kb.info.path) {
                return; // 繋がったまま
            }
            log::info!("キーボードが外れました: {}", kb.info.path);
            self.keyboard = None;
        }

        let changed = paths != self.last_candidates;
        let retry = force || changed || self.status.status == KeyboardState::PermissionDenied;
        self.last_candidates = paths;
        if !retry {
            return;
        }
        match keyboard::discover(self.backend.as_mut()) {
            Discovery::Connected(kb) => {
                let status = kb.status();
                self.keyboard = Some(kb);
                self.set_status(status);
            }
            Discovery::Failed(status) => self.set_status(status),
        }
    }

    /// 通信に失敗したら切断扱いにして、次の列挙で繋ぎ直す。
    fn on_device_error(&mut self, e: &HidError) {
        log::warn!("キーボードとの通信に失敗したので切断します: {e}");
        self.keyboard = None;
        self.last_candidates.clear();
        self.set_status(KeyboardStatus {
            status: KeyboardState::Error,
            message: Some(format!("キーボードとの通信に失敗しました: {e}")),
            keyboard: None,
        });
    }

    fn not_connected(&self) -> ErrorBody {
        let reason = self.status.message.clone().unwrap_or_default();
        ErrorBody::new(
            ErrorCode::NotConnected,
            format!("キーボードが繋がっていません。{reason}"),
        )
    }

    /// 要求1件を処理する。
    pub fn handle(&mut self, request: Request) -> Result<Value, ErrorBody> {
        fn to_value<T: serde::Serialize>(v: &T) -> Result<Value, ErrorBody> {
            serde_json::to_value(v).map_err(|e| ErrorBody::new(ErrorCode::Internal, e.to_string()))
        }
        match request {
            // hello はサーバーが処理するのでここには来ない
            Request::Hello(_) => Err(ErrorBody::new(
                ErrorCode::Internal,
                "hello は IPC サーバーが処理します",
            )),
            Request::DiagnosticsGet => to_value(&diagnostics::collect(&self.status)),
            Request::VialModeGet => to_value(&VialMode {
                active: self.vial_mode,
            }),
            Request::KeyboardGet => to_value(&self.status),
            Request::KeymapGet => {
                let Some(kb) = self.keyboard.as_mut() else {
                    return Err(self.not_connected());
                };
                match keymap_service::read_keymap(kb) {
                    Ok(r) => to_value(&r),
                    Err(e) => {
                        let body = keymap_service::device_error(e.clone());
                        self.on_device_error(&e);
                        Err(body)
                    }
                }
            }
            Request::KeymapApply(p) => {
                if self.vial_mode {
                    return Err(ErrorBody::new(
                        ErrorCode::VialModeActive,
                        "Vialモード中は書き込めません",
                    ));
                }
                let Some(kb) = self.keyboard.as_mut() else {
                    return Err(self.not_connected());
                };
                let report = keymap_service::apply_verified(kb, &p);
                // 書けたキーは、途中で止まっても1キーずつ知らせる（ipc.md §4.7 手順 5）
                for r in report.changes.iter().filter(|r| r.written) {
                    self.broadcaster.send(&Event::KeymapChanged(KeyChanged {
                        layer: r.layer,
                        row: r.row,
                        col: r.col,
                        keycode: r.after,
                    }));
                }
                match report.into_result() {
                    Ok(r) => to_value(&r),
                    Err(f) => {
                        if let Some(e) = &f.device {
                            self.on_device_error(e);
                        }
                        Err(f.body)
                    }
                }
            }
            req @ (Request::MacroList
            | Request::MacroGet(_)
            | Request::MacroPlan(_)
            | Request::MacroApply(_)
            | Request::MacroTest(_)
            | Request::ActionList
            | Request::ActionGet(_)
            | Request::ActionPlan(_)
            | Request::ActionApply(_)) => match self.macros.as_mut() {
                Some(m) => m.handle(req),
                None => Err(ErrorBody::new(ErrorCode::Internal, "マクロは使えません")),
            },
            Request::KeymapSetKey(p) => {
                if self.vial_mode {
                    return Err(ErrorBody::new(
                        ErrorCode::VialModeActive,
                        "Vialモード中は書き込めません",
                    ));
                }
                let Some(kb) = self.keyboard.as_mut() else {
                    return Err(self.not_connected());
                };
                match keymap_service::set_key_verified(kb, p) {
                    Ok(r) => {
                        if r.written {
                            self.broadcaster.send(&Event::KeymapChanged(KeyChanged {
                                layer: r.layer,
                                row: r.row,
                                col: r.col,
                                keycode: r.after,
                            }));
                        }
                        to_value(&r)
                    }
                    Err(SetKeyError::Device(e)) => {
                        let body = keymap_service::device_error(e.clone());
                        self.on_device_error(&e);
                        Err(body)
                    }
                    Err(err) => Err(err.into_body()),
                }
            }
        }
    }
}
