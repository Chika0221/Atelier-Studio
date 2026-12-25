//! Windows のトレイ（`tray-icon`）。[`super`] の型を移し替えるだけ。**Windows の実機では未確認**。
//!
//! Win32 のトレイは、作ったスレッドがメッセージループを回さないと動かない。そこで専用スレッドで
//! 「作る → `GetMessageW` で回す」を行う。状態の更新は、値をチャネルに入れてから `PostThreadMessageW` で
//! そのスレッドを起こす（トレイの型は別スレッドへ渡せないので、触るのは常にこのスレッド）。

use std::sync::Arc;
use std::sync::mpsc::{self, Receiver, Sender};
use std::thread;

use tray_icon::menu::{CheckMenuItem, Menu, MenuEvent, MenuItem, PredefinedMenuItem};
use tray_icon::{Icon, MouseButton, MouseButtonState, TrayIcon, TrayIconBuilder, TrayIconEvent};
use windows_sys::Win32::System::Threading::GetCurrentThreadId;
use windows_sys::Win32::UI::WindowsAndMessaging::{
    DispatchMessageW, GetMessageW, MSG, PM_NOREMOVE, PeekMessageW, PostThreadMessageW, TranslateMessage,
    WM_APP,
};

use super::{MenuEntry, TrayCommand, TraySink, TrayState, draw_icon};
use crate::app::AppMessage;

/// メニュー項目の id。クリックの通知には id しか来ないので、操作を文字列にして持たせる。
fn command_id(command: TrayCommand) -> &'static str {
    match command {
        TrayCommand::OpenWindow => "open",
        TrayCommand::SetVialMode(true) => "vial_on",
        TrayCommand::SetVialMode(false) => "vial_off",
        TrayCommand::Undo => "undo",
        TrayCommand::KeepTrial => "trial_keep",
        TrayCommand::RevertTrial => "trial_revert",
    }
}

fn command_from_id(id: &str) -> Option<TrayCommand> {
    [
        TrayCommand::OpenWindow,
        TrayCommand::SetVialMode(true),
        TrayCommand::SetVialMode(false),
        TrayCommand::Undo,
        TrayCommand::KeepTrial,
        TrayCommand::RevertTrial,
    ]
    .into_iter()
    .find(|&c| command_id(c) == id)
}

/// Win32 のメニューでは `&` がアクセスキーの印になるので、そのまま出すには重ねる。
fn escape(label: &str) -> String {
    label.replace('&', "&&")
}

fn build_menu(state: &TrayState) -> tray_icon::menu::Result<Menu> {
    let menu = Menu::new();
    for (i, entry) in state.menu().into_iter().enumerate() {
        match entry {
            MenuEntry::Separator => menu.append(&PredefinedMenuItem::separator())?,
            MenuEntry::Item {
                label,
                enabled,
                command,
            } => {
                // 同じ操作の項目が2つある（承認待ち）ので、id の後ろに行番号を付けて区別する
                let id = format!("{}:{i}", command.map_or("none", command_id));
                menu.append(&MenuItem::with_id(id, escape(&label), enabled, None))?;
            }
            MenuEntry::Check {
                label,
                checked,
                command,
            } => {
                let id = format!("{}:{i}", command_id(command));
                menu.append(&CheckMenuItem::with_id(id, escape(&label), true, checked, None))?;
            }
        }
    }
    Ok(menu)
}

fn icon_of(state: &TrayState) -> Option<Icon> {
    Icon::from_rgba(draw_icon(state.icon_kind(), 32), 32, 32)
        .map_err(|e| log::warn!("トレイのアイコンを作れません: {e}"))
        .ok()
}

fn tooltip_of(state: &TrayState) -> String {
    format!("Atelier: {}", state.status_label())
}

fn apply(tray: &TrayIcon, state: &TrayState) {
    match build_menu(state) {
        Ok(menu) => tray.set_menu(Some(Box::new(menu))),
        Err(e) => log::warn!("トレイのメニューを作れません: {e}"),
    }
    if let Err(e) = tray.set_icon(icon_of(state)) {
        log::warn!("トレイのアイコンを更新できません: {e}");
    }
    if let Err(e) = tray.set_tooltip(Some(tooltip_of(state))) {
        log::warn!("トレイの説明を更新できません: {e}");
    }
}

fn set_handlers(commands: Sender<AppMessage>) {
    let menu_commands = commands.clone();
    // muda のハンドラは `Arc`（共有できる入れ物）で渡す
    MenuEvent::set_event_handler(Some(Arc::new(move |e: MenuEvent| {
        let id = e.id.0.split(':').next().unwrap_or_default();
        if let Some(c) = command_from_id(id) {
            let _ = menu_commands.send(AppMessage::Tray(c));
        }
    })));
    TrayIconEvent::set_event_handler(Some(move |e: TrayIconEvent| {
        if let TrayIconEvent::Click {
            button: MouseButton::Left,
            button_state: MouseButtonState::Up,
            ..
        } = e
        {
            let _ = commands.send(AppMessage::Tray(TrayCommand::OpenWindow));
        }
    }));
}

/// トレイのスレッドの本体。
fn run(commands: Sender<AppMessage>, states: Receiver<TrayState>, ready: Sender<u32>) {
    let mut msg = MSG::default();
    // SAFETY: `msg` は有効な書き込み先。このスレッドのメッセージキューを先に作らせるための呼び出し
    let thread_id = unsafe {
        PeekMessageW(&mut msg, std::ptr::null_mut(), 0, 0, PM_NOREMOVE);
        GetCurrentThreadId()
    };
    set_handlers(commands);

    let state = TrayState::default();
    let mut builder = TrayIconBuilder::new()
        .with_tooltip(tooltip_of(&state))
        // 左クリックはウィンドウを開くのに使う（メニューは右クリック）
        .with_menu_on_left_click(false);
    if let Some(icon) = icon_of(&state) {
        builder = builder.with_icon(icon);
    }
    if let Ok(menu) = build_menu(&state) {
        builder = builder.with_menu(Box::new(menu));
    }
    let tray = match builder.build() {
        Ok(t) => t,
        Err(e) => {
            log::warn!("トレイを使えません（デーモンはそのまま動きます）: {e}");
            return;
        }
    };
    if ready.send(thread_id).is_err() {
        return;
    }

    // GetMessageW はメッセージが来るまで寝る（ポーリングしない）。0 は終了、-1 はエラー
    // SAFETY: `msg` は有効な書き込み先で、同じスレッドで取り出して配る
    while unsafe { GetMessageW(&mut msg, std::ptr::null_mut(), 0, 0) } > 0 {
        unsafe {
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
        // メニューを開いている間は起こすメッセージが捨てられることがあるので、何が来ても毎回確かめる
        if let Some(state) = states.try_iter().last() {
            apply(&tray, &state);
        }
    }
}

pub(super) fn spawn(commands: Sender<AppMessage>) -> Option<TraySink> {
    let (state_tx, state_rx) = mpsc::channel::<TrayState>();
    let (ready_tx, ready_rx) = mpsc::channel();
    let spawned = thread::Builder::new()
        .name("tray".into())
        .spawn(move || run(commands, state_rx, ready_tx));
    if let Err(e) = spawned {
        log::warn!("トレイのスレッドを起動できません: {e}");
        return None;
    }
    // トレイを作れなければ `ready_tx` が捨てられて、ここはエラーで戻る
    let thread_id = ready_rx.recv().ok()?;
    Some(Box::new(move |state| {
        if state_tx.send(state).is_ok() {
            // SAFETY: 自分のプロセスのスレッドに引数の無いメッセージを送るだけ
            unsafe {
                PostThreadMessageW(thread_id, WM_APP, 0, 0);
            }
        }
    }))
}
