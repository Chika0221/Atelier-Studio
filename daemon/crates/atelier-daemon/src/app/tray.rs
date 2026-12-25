//! トレイとのやり取り（[`crate::tray`]）。`App` の一部。
//!
//! ここは OS を知らない。状態を [`TrayState`] にまとめ、[`TrayCommand`] を既存の処理に繋ぐだけ。

use std::time::Instant;

use atelier_ipc::message::{Caller, KeyboardState};

use super::App;
use super::trial::RevertCause;
use crate::gui_launcher::{GuiLauncher, Launch};
use crate::history::Move;
use crate::tray::{TrayCommand, TrayKeyboard, TraySink, TrayState, TrayTrial};

/// 監査ログの `command`。出どころは GUI と同じ（デスクトップで人が操作している）で、これで区別する。
const UNDO_COMMAND: &str = "tray.undo";

impl App {
    /// トレイに状態を渡す口を持たせる。
    pub fn with_tray(mut self, sink: TraySink) -> Self {
        self.tray = Some(sink);
        self
    }

    /// GUI の起動方法を差し替える（既定は起動できない。main が実物を渡す）。
    pub fn with_launcher(mut self, launcher: Box<dyn GuiLauncher>) -> Self {
        self.launcher = launcher;
        self
    }

    /// 今の状態をトレイの表示用にまとめる。
    pub fn tray_state(&self) -> TrayState {
        let keyboard = if self.vial_mode {
            TrayKeyboard::VialMode
        } else {
            match (&self.status.status, &self.status.keyboard) {
                (KeyboardState::Connected, Some(k)) => TrayKeyboard::Connected(k.name.clone()),
                _ => TrayKeyboard::Disconnected,
            }
        };
        let can_undo = match (&self.history, &self.keyboard) {
            (Some(h), Some(kb)) => h.can_undo(&kb.uid_hex()),
            _ => false,
        };
        TrayState {
            keyboard,
            can_undo,
            pending: self.approvals.len(),
            trial: self.trial.as_ref().and_then(|t| {
                t.record().map(|_| {
                    if t.deadline().is_some() {
                        TrayTrial::Running
                    } else {
                        TrayTrial::Waiting
                    }
                })
            }),
        }
    }

    /// 前に渡したものから変わっていれば、トレイに渡す。
    pub fn publish_tray(&mut self) {
        if self.tray.is_none() {
            return;
        }
        let state = self.tray_state();
        if self.tray_published.as_ref() == Some(&state) {
            return;
        }
        if let Some(sink) = &self.tray {
            sink(state.clone());
        }
        self.tray_published = Some(state);
    }

    /// トレイからの操作1件。
    pub fn handle_tray(&mut self, command: TrayCommand) {
        match command {
            TrayCommand::OpenWindow => self.open_window(),
            TrayCommand::SetVialMode(active) => {
                if let Err(e) = self.set_vial_mode(active, Caller::gui()) {
                    log::warn!("{}", e.message);
                    self.notifier
                        .notify("Atelier: Vialモードを切り替えられませんでした", &e.message);
                }
            }
            TrayCommand::KeepTrial => {
                if let Err(e) = self.trial_keep(Caller::gui(), Instant::now()) {
                    log::warn!("トレイからの試し打ちの維持に失敗しました: {}", e.message);
                    self.notifier
                        .notify("Atelier: 試し打ちを維持できませんでした", &e.message);
                }
            }
            TrayCommand::RevertTrial => {
                if let Err(e) = self.trial_revert(RevertCause::Manual(Caller::gui())) {
                    log::warn!("トレイから試し打ちを戻せません: {}", e.message);
                    self.notifier
                        .notify("Atelier: 試し打ちを戻せませんでした", &e.message);
                }
            }
            // GUI の即時の Undo と同じ経路（照合・履歴・監査ログ・イベント）
            TrayCommand::Undo => {
                if let Err(e) = self.history_write(Move::Undo, Caller::gui(), Some(UNDO_COMMAND.into()), None)
                {
                    log::warn!("トレイからの Undo に失敗しました: {}", e.message);
                    self.notifier
                        .notify("Atelier: 直前の変更を戻せませんでした", &e.message);
                }
            }
        }
    }

    fn open_window(&mut self) {
        // ウィンドウを前に出す手段は無いので、開いていることだけ知らせる
        if self.broadcaster.has_gui() {
            self.notifier
                .notify("Atelier", "設定ウィンドウはすでに開いています");
            return;
        }
        match self.launcher.launch() {
            Ok(Launch::Started) => log::info!("GUI を起動しました"),
            Ok(Launch::AlreadyRunning) => log::info!("GUI は起動中です"),
            Err(e) => {
                log::warn!("{e}");
                self.notifier.notify("Atelier: ウィンドウを開けません", &e);
            }
        }
    }
}
