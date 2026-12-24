//! トレイからの操作（`app/tray.rs`）。偽キーボードと偽の起動口だけを使う。

use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::mpsc;
use std::time::Duration;

use super::*;
use crate::app::AppMessage;
use crate::audit::AuditLog;
use crate::gui_launcher::{GuiLauncher, Launch};
use crate::history::HistoryService;
use crate::macros::tests::TempDir;
use crate::notify::RecordingNotifier;
use crate::tray::{TrayCommand, TrayKeyboard, TrayState};

/// 起動した回数を数えるだけの GUI 起動口。
#[derive(Clone, Default)]
struct CountingLauncher(Arc<AtomicUsize>);

impl GuiLauncher for CountingLauncher {
    fn launch(&mut self) -> Result<Launch, String> {
        self.0.fetch_add(1, Ordering::SeqCst);
        Ok(Launch::Started)
    }
}

struct Env {
    app: App,
    st: Arc<Mutex<FakeState>>,
    broadcaster: Broadcaster,
    notes: RecordingNotifier,
    launches: CountingLauncher,
    tmp: TempDir,
}

impl Env {
    fn new() -> Self {
        let st = keyboard_state();
        let tmp = TempDir::new("app-tray");
        let shared = Shared::default();
        shared.0.lock().unwrap().devices =
            vec![(FakeBackend::raw_hid_info("/dev/hidraw7"), Some(st.clone()))];
        let broadcaster = Broadcaster::default();
        let notes = RecordingNotifier::default();
        let launches = CountingLauncher::default();
        let mut app = App::new(Box::new(shared), broadcaster.clone())
            .with_history(HistoryService::load(tmp.path().to_path_buf()))
            .with_audit(AuditLog::new(tmp.path().to_path_buf()))
            .with_notifier(Box::new(notes.clone()))
            .with_launcher(Box::new(launches.clone()));
        app.rescan(true);
        Self {
            app,
            st,
            broadcaster,
            notes,
            launches,
            tmp,
        }
    }

    fn write_key(&mut self) {
        self.app
            .handle(Request::KeymapSetKey(SetKeyParams {
                layer: 0,
                row: 0,
                col: 0,
                keycode: 0x29,
                expected: 0x04,
            }))
            .unwrap();
    }

    fn keycode(&self) -> u16 {
        self.st.lock().unwrap().keycode(0, 0, 0)
    }
}

#[test]
fn state_reflects_keyboard_history_and_vial_mode() {
    let mut env = Env::new();
    let s = env.app.tray_state();
    assert!(matches!(s.keyboard, TrayKeyboard::Connected(_)));
    assert!(!s.can_undo);
    env.write_key();
    assert!(env.app.tray_state().can_undo);

    env.app.handle_tray(TrayCommand::SetVialMode(true));
    let s = env.app.tray_state();
    assert_eq!(s.keyboard, TrayKeyboard::VialMode);
    assert!(!s.can_undo);

    env.app.handle_tray(TrayCommand::SetVialMode(false));
    assert!(matches!(
        env.app.tray_state().keyboard,
        TrayKeyboard::Connected(_)
    ));
}

#[test]
fn undo_writes_back_and_is_recorded_as_a_gui_operation() {
    let mut env = Env::new();
    env.write_key();
    let events = env.broadcaster.subscribe();

    env.app.handle_tray(TrayCommand::Undo);

    assert_eq!(env.keycode(), 0x04);
    assert!(!env.app.tray_state().can_undo);
    let events: Vec<Event> = events.try_iter().map(|l| Event::decode(&l).unwrap()).collect();
    assert!(events.iter().any(|e| matches!(e, Event::KeymapChanged(_))));
    assert!(events.iter().any(|e| matches!(
        e,
        Event::HistoryChanged(h) if h.source == Some(HistorySource::Gui)
    )));
    let audit = AuditLog::new(env.tmp.path().to_path_buf()).list(None, None);
    let last = audit.last().unwrap();
    assert_eq!(last.command, "tray.undo");
    assert_eq!(last.caller, HistorySource::Gui);
    assert_eq!(last.result, AuditResult::Ok);
    assert!(env.notes.0.lock().unwrap().is_empty());
}

#[test]
fn a_failed_undo_is_notified() {
    let mut env = Env::new();
    env.app.handle_tray(TrayCommand::Undo);
    let notes = env.notes.0.lock().unwrap();
    assert_eq!(notes.len(), 1);
    assert!(notes[0].1.contains("戻せる変更がありません"));
    assert_eq!(env.keycode(), 0x04);
}

#[test]
fn open_window_does_not_launch_while_a_gui_is_connected() {
    let mut env = Env::new();
    // CLI が繋がっていても GUI は起動する
    let _cli = env.broadcaster.subscribe_as(ClientKind::Cli);
    env.app.handle_tray(TrayCommand::OpenWindow);
    assert_eq!(env.launches.0.load(Ordering::SeqCst), 1);

    let _gui = env.broadcaster.subscribe_as(ClientKind::Gui);
    env.app.handle_tray(TrayCommand::OpenWindow);
    assert_eq!(env.launches.0.load(Ordering::SeqCst), 1);
}

#[test]
fn run_publishes_only_changes_and_wakes_on_tray_commands() {
    let env = Env::new();
    let (state_tx, state_rx) = mpsc::channel::<TrayState>();
    let app = env.app.with_tray(Box::new(move |s| {
        let _ = state_tx.send(s);
    }));
    let (tx, rx) = mpsc::channel();
    let thread = std::thread::spawn(move || app.run(rx));
    let next = || state_rx.recv_timeout(Duration::from_secs(10)).unwrap();

    assert!(matches!(next().keyboard, TrayKeyboard::Connected(_)));
    // 同じ値の指定では送られないので、次に届くのは切り替わった状態
    tx.send(AppMessage::Tray(TrayCommand::SetVialMode(false)))
        .unwrap();
    tx.send(AppMessage::Tray(TrayCommand::SetVialMode(true))).unwrap();
    assert_eq!(next().keyboard, TrayKeyboard::VialMode);

    drop(tx);
    thread.join().unwrap();
}

#[test]
fn works_without_a_tray() {
    let mut env = Env::new();
    // 口が無くても何もしないだけ
    env.app.publish_tray();
    env.app.handle_tray(TrayCommand::SetVialMode(true));
    env.app.publish_tray();
    // 口の先（トレイのスレッド）が無くなっていても落ちない
    let (state_tx, state_rx) = mpsc::channel::<TrayState>();
    drop(state_rx);
    let mut app = env.app.with_tray(Box::new(move |s| {
        let _ = state_tx.send(s);
    }));
    app.publish_tray();
    app.handle_tray(TrayCommand::SetVialMode(false));
    app.publish_tray();
    assert_eq!(app.status().status, KeyboardState::Connected);
}
