//! トレイ。OS に依らない「トレイに出す状態」と「トレイからの操作」、そこから決まるメニューとアイコン。
//!
//! 状態機械（[`crate::app::App`]）が知っているのはここの型だけで、OS ごとの実装は変換だけをする。
//!
//! - App → トレイ: [`TrayState`]（変わったときだけ送る）
//! - トレイ → App: [`TrayCommand`]（IPC の要求と同じチャネルに入るので、状態機械のスレッドがそのまま起きる）
//!
//! - Linux: [`linux`]（`ksni`。D-Bus の StatusNotifierItem）
//! - Windows: [`windows`]（`tray-icon` と Win32 メッセージループ。**実機では未確認**）
//!
//! どちらも専用のスレッドで動かす。失敗してもトレイが出ないだけで、デーモンは動き続ける。

use std::sync::mpsc::Sender;

use crate::app::AppMessage;

// cfg(...) は「条件に合う OS のビルドにだけ含める」指定。合わない側は型検査もされない
// （Dart の `Platform.isLinux` は実行時の分岐だが、こちらはコンパイル時の分岐）。
#[cfg(target_os = "linux")]
pub mod linux;
#[cfg(windows)]
pub mod windows;

/// トレイに出すキーボードの状態。
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub enum TrayKeyboard {
    /// 繋がっている（キーボード名）。
    Connected(String),
    #[default]
    Disconnected,
    VialMode,
}

/// トレイに出す試し打ちの状態（残り秒数は出さない。毎秒の作り直しを避ける）。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TrayTrial {
    /// 期限まで数えている。
    Running,
    /// 元に戻すのを待っている。
    Waiting,
}

/// トレイに出す状態。これが変わったときだけ表示を作り直す。
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct TrayState {
    pub keyboard: TrayKeyboard,
    /// ［直前の変更を戻す］を押せるか。
    pub can_undo: bool,
    /// 承認待ちの件数。
    pub pending: usize,
    pub trial: Option<TrayTrial>,
}

/// トレイからの操作。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TrayCommand {
    OpenWindow,
    /// 切り替え後の値。
    SetVialMode(bool),
    Undo,
    /// 試し打ちを維持する。
    KeepTrial,
    /// 試し打ちを今すぐ戻す。
    RevertTrial,
}

/// メニューの1行。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum MenuEntry {
    /// 普通の項目。`command` が `None` なら押せない表示だけの行。
    Item {
        label: String,
        enabled: bool,
        command: Option<TrayCommand>,
    },
    /// チェック付きの項目。押すと `command` を送る。
    Check {
        label: String,
        checked: bool,
        command: TrayCommand,
    },
    Separator,
}

impl TrayState {
    pub fn status_label(&self) -> String {
        match &self.keyboard {
            TrayKeyboard::Connected(name) => name.clone(),
            TrayKeyboard::Disconnected => "キーボード未接続".into(),
            TrayKeyboard::VialMode => "Vialモード中".into(),
        }
    }

    pub fn icon_kind(&self) -> IconKind {
        match self.keyboard {
            TrayKeyboard::Connected(_) => IconKind::Normal,
            TrayKeyboard::Disconnected => IconKind::Disconnected,
            TrayKeyboard::VialMode => IconKind::Vial,
        }
    }

    pub fn menu(&self) -> Vec<MenuEntry> {
        let vial = self.keyboard == TrayKeyboard::VialMode;
        let item = |label: &str, enabled, command| MenuEntry::Item {
            label: label.into(),
            enabled,
            command,
        };
        let mut menu = vec![
            item(&self.status_label(), false, None),
            MenuEntry::Separator,
            item("ウィンドウを開く", true, Some(TrayCommand::OpenWindow)),
            MenuEntry::Check {
                label: "Vialモード".into(),
                checked: vial,
                command: TrayCommand::SetVialMode(!vial),
            },
            item(
                "直前の変更を戻す",
                self.can_undo && !vial,
                Some(TrayCommand::Undo),
            ),
        ];
        if let Some(trial) = self.trial {
            menu.push(MenuEntry::Separator);
            if trial == TrayTrial::Running {
                menu.push(item("試し打ちを維持する", true, Some(TrayCommand::KeepTrial)));
            }
            menu.push(item(
                "試し打ちを今すぐ戻す",
                matches!(self.keyboard, TrayKeyboard::Connected(_)),
                Some(TrayCommand::RevertTrial),
            ));
        }
        // 承認はトレイからはしない（中身を見ずに承認できないように、GUI を開くだけ）
        if self.pending > 0 {
            menu.push(MenuEntry::Separator);
            menu.push(item(
                &format!("承認待ち {} 件（開いて確認）", self.pending),
                true,
                Some(TrayCommand::OpenWindow),
            ));
        }
        menu
    }
}

/// アイコンの種類。色だけでなく形でも見分けられるようにしている。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum IconKind {
    /// 青い面に白いキー。
    Normal,
    /// 橙の面に白い「V」。
    Vial,
    /// 灰色の枠とキーに斜線（面は塗らない）。
    Disconnected,
}

/// `size` × `size` の RGBA（1ピクセル4バイト）を描く。外部の画像は使わない。
pub fn draw_icon(kind: IconKind, size: u32) -> Vec<u8> {
    const WHITE: [u8; 4] = [255, 255, 255, 255];
    const BLUE: [u8; 4] = [0x3D, 0x7E, 0xEA, 255];
    const ORANGE: [u8; 4] = [0xE8, 0x7A, 0x1E, 255];
    const GRAY: [u8; 4] = [0x9A, 0x9A, 0x9A, 255];
    const CLEAR: [u8; 4] = [0, 0, 0, 0];

    // 32 × 32 のマス目で形を決め、実際の大きさに引き伸ばす
    let pixel = |x: i32, y: i32| -> [u8; 4] {
        let in_rect = |l, t, r, b| x >= l && x < r && y >= t && y < b;
        // 角を落とした面
        let plate = in_rect(1, 4, 31, 28) && ((3..29).contains(&x) || (6..26).contains(&y));
        // 3 列 × 2 段のキーと、下の長いキー
        let keys = [5, 13, 21]
            .iter()
            .any(|&l| in_rect(l, 8, l + 6, 13) || in_rect(l, 15, l + 6, 20))
            || in_rect(9, 22, 23, 25);
        match kind {
            IconKind::Normal if keys => WHITE,
            IconKind::Normal if plate => BLUE,
            IconKind::Vial => {
                // 「V」: 上の左右から下の中央へ向かう2本の線
                let v = (7..26).contains(&y) && ((x - 8) - (y - 7) * 8 / 19).abs() <= 2
                    || (7..26).contains(&y) && ((23 - x) - (y - 7) * 8 / 19).abs() <= 2;
                if plate && v {
                    WHITE
                } else if plate {
                    ORANGE
                } else {
                    CLEAR
                }
            }
            IconKind::Disconnected => {
                let border = plate && !in_rect(3, 6, 29, 26);
                let slash = in_rect(2, 2, 30, 30) && (x + y - 31).abs() <= 1;
                if border || keys || slash { GRAY } else { CLEAR }
            }
            IconKind::Normal => CLEAR,
        }
    };

    (0..size * size)
        .flat_map(|i| {
            let (x, y) = (i % size, i / size);
            pixel((x * 32 / size) as i32, (y * 32 / size) as i32)
        })
        .collect()
}

/// App に状態を渡す口。`Box<dyn Fn>` は「中身の型を問わない関数オブジェクト」（Dart の `void Function(TrayState)`）。
pub type TraySink = Box<dyn Fn(TrayState) + Send>;

/// この OS のトレイを別スレッドで起動し、状態を渡す口を返す。トレイの無い OS では `None`。
///
/// `commands` はトレイのスレッドに所有権ごと渡す（move）。操作はこのチャネルで状態機械に届く。
pub fn spawn(commands: Sender<AppMessage>) -> Option<TraySink> {
    #[cfg(target_os = "linux")]
    {
        linux::spawn(commands)
    }
    #[cfg(windows)]
    {
        windows::spawn(commands)
    }
    #[cfg(not(any(target_os = "linux", windows)))]
    {
        let _ = commands;
        None
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn state(keyboard: TrayKeyboard, can_undo: bool, pending: usize) -> TrayState {
        TrayState {
            keyboard,
            can_undo,
            pending,
            trial: None,
        }
    }

    #[test]
    fn trial_adds_keep_and_revert() {
        let commands = |trial| -> Vec<TrayCommand> {
            let mut s = state(TrayKeyboard::Connected("k".into()), true, 0);
            s.trial = trial;
            s.menu()
                .into_iter()
                .filter_map(|e| match e {
                    MenuEntry::Item { command, .. } => command,
                    _ => None,
                })
                .filter(|c| matches!(c, TrayCommand::KeepTrial | TrayCommand::RevertTrial))
                .collect()
        };
        assert!(commands(None).is_empty());
        assert_eq!(
            commands(Some(TrayTrial::Running)),
            [TrayCommand::KeepTrial, TrayCommand::RevertTrial]
        );
        assert_eq!(commands(Some(TrayTrial::Waiting)), [TrayCommand::RevertTrial]);
    }

    fn undo_enabled(s: &TrayState) -> bool {
        s.menu().iter().any(|e| {
            matches!(
                e,
                MenuEntry::Item {
                    enabled: true,
                    command: Some(TrayCommand::Undo),
                    ..
                }
            )
        })
    }

    #[test]
    fn menu_follows_state() {
        let s = state(TrayKeyboard::Connected("Atelier Board".into()), true, 0);
        let menu = s.menu();
        assert_eq!(
            menu[0],
            MenuEntry::Item {
                label: "Atelier Board".into(),
                enabled: false,
                command: None
            }
        );
        assert!(menu.contains(&MenuEntry::Check {
            label: "Vialモード".into(),
            checked: false,
            command: TrayCommand::SetVialMode(true),
        }));
        assert!(undo_enabled(&s));
        assert_eq!(menu.len(), 5, "承認待ちが無ければ行を出さない");
    }

    #[test]
    fn vial_mode_checks_the_item_and_disables_undo() {
        let s = state(TrayKeyboard::VialMode, true, 0);
        assert!(s.menu().contains(&MenuEntry::Check {
            label: "Vialモード".into(),
            checked: true,
            command: TrayCommand::SetVialMode(false),
        }));
        assert!(!undo_enabled(&s));
        assert_eq!(s.status_label(), "Vialモード中");
    }

    #[test]
    fn pending_approvals_only_open_the_window() {
        let s = state(TrayKeyboard::Disconnected, false, 2);
        assert!(!undo_enabled(&s));
        assert_eq!(
            s.menu().last(),
            Some(&MenuEntry::Item {
                label: "承認待ち 2 件（開いて確認）".into(),
                enabled: true,
                command: Some(TrayCommand::OpenWindow),
            })
        );
    }

    #[test]
    fn icons_differ_by_kind() {
        let kinds = [IconKind::Normal, IconKind::Vial, IconKind::Disconnected];
        let icons: Vec<_> = kinds.iter().map(|&k| draw_icon(k, 32)).collect();
        for icon in &icons {
            assert_eq!(icon.len(), 32 * 32 * 4);
        }
        assert!(icons[0] != icons[1] && icons[1] != icons[2] && icons[0] != icons[2]);
    }
}
