//! Linux のトレイ（`ksni`: D-Bus の StatusNotifierItem）。[`super`] の型を ksni の型に移し替えるだけ。
//!
//! バー（StatusNotifierWatcher）が居なくてもエラーにせず待ち、後から起動したら ksni が登録し直す
//! （`assume_sni_available`）。D-Bus 自体が無いときはトレイ無しで続ける。

use std::sync::mpsc::{self, Sender};
use std::thread;

use ksni::blocking::TrayMethods;
use ksni::menu::{CheckmarkItem, StandardItem};
use ksni::{Category, Icon, MenuItem, ToolTip, Tray};

use super::{MenuEntry, TrayCommand, TraySink, TrayState, draw_icon};
use crate::app::AppMessage;

/// ksni に渡す値。ksni のスレッドがこれを所有し、書き換えは `Handle::update` を通す。
struct AtelierTray {
    state: TrayState,
    commands: Sender<AppMessage>,
}

impl AtelierTray {
    fn send(&self, command: TrayCommand) {
        // 受け口が無いのはデーモンの終了中だけなので、捨ててよい
        let _ = self.commands.send(AppMessage::Tray(command));
    }
}

/// dbusmenu では `_` がアクセスキーの印になるので、そのまま出すには重ねる。
fn escape(label: String) -> String {
    label.replace('_', "__")
}

impl Tray for AtelierTray {
    fn id(&self) -> String {
        "atelier-studio".into()
    }

    fn title(&self) -> String {
        "Atelier".into()
    }

    fn category(&self) -> Category {
        Category::Hardware
    }

    fn tool_tip(&self) -> ToolTip {
        ToolTip {
            title: "Atelier".into(),
            description: self.state.status_label(),
            ..Default::default()
        }
    }

    fn icon_pixmap(&self) -> Vec<Icon> {
        [22, 32, 48]
            .into_iter()
            .map(|size| {
                let mut data = draw_icon(self.state.icon_kind(), size);
                // SNI は ARGB の順なので、RGBA の4バイトを1つ右へ回す
                for px in data.as_chunks_mut::<4>().0 {
                    px.rotate_right(1);
                }
                Icon {
                    width: size as i32,
                    height: size as i32,
                    data,
                }
            })
            .collect()
    }

    /// 左クリック。
    fn activate(&mut self, _x: i32, _y: i32) {
        self.send(TrayCommand::OpenWindow);
    }

    fn menu(&self) -> Vec<MenuItem<Self>> {
        self.state
            .menu()
            .into_iter()
            .map(|entry| match entry {
                MenuEntry::Separator => MenuItem::Separator,
                MenuEntry::Item {
                    label,
                    enabled,
                    command,
                } => StandardItem {
                    label: escape(label),
                    enabled,
                    // `move` はクロージャに `command` の値を持たせる指定。メニューはこの関数より長生きするため
                    activate: Box::new(move |tray: &mut Self| {
                        if let Some(c) = command {
                            tray.send(c);
                        }
                    }),
                    ..Default::default()
                }
                .into(),
                // チェックはここで切り替えない。状態機械が切り替えた結果が `TrayState` で届く
                MenuEntry::Check {
                    label,
                    checked,
                    command,
                } => CheckmarkItem {
                    label: escape(label),
                    checked,
                    activate: Box::new(move |tray: &mut Self| tray.send(command)),
                    ..Default::default()
                }
                .into(),
            })
            .collect()
    }
}

pub(super) fn spawn(commands: Sender<AppMessage>) -> Option<TraySink> {
    let (tx, rx) = mpsc::channel::<TrayState>();
    // D-Bus の応答が遅くても状態機械を止めないように、登録と更新は別スレッドで行う
    let spawned = thread::Builder::new().name("tray".into()).spawn(move || {
        let tray = AtelierTray {
            state: TrayState::default(),
            commands,
        };
        let handle = match tray.assume_sni_available(true).spawn() {
            Ok(h) => h,
            Err(e) => {
                log::warn!("トレイを使えません（デーモンはそのまま動きます）: {e}");
                return;
            }
        };
        for state in rx {
            if handle.update(|t| t.state = state).is_none() {
                log::warn!("トレイのサービスが終了しました");
                break;
            }
        }
    });
    if let Err(e) = spawned {
        log::warn!("トレイのスレッドを起動できません: {e}");
        return None;
    }
    Some(Box::new(move |state| {
        // トレイが使えなかったときは受け口が無いので、黙って捨てる
        let _ = tx.send(state);
    }))
}
