//! Vialモードの手動切り替え（ipc.md §4.3.1）。偽キーボードだけを使う。

use std::sync::atomic::{AtomicUsize, Ordering};

use super::*;
use atelier_ipc::server::{Connection, Incoming};

/// 列挙した回数を数える HidBackend。
#[derive(Clone)]
struct Counting {
    inner: Shared,
    enumerated: Arc<AtomicUsize>,
}

impl HidBackend for Counting {
    fn enumerate(&mut self) -> Result<Vec<DeviceInfo>, HidError> {
        self.enumerated.fetch_add(1, Ordering::SeqCst);
        self.inner.enumerate()
    }
    fn open(&mut self, info: &DeviceInfo) -> Result<Box<dyn RawHid>, HidError> {
        self.inner.open(info)
    }
}

fn set_mode(app: &mut App, active: bool) -> VialMode {
    let v = app.handle(Request::VialModeSet(VialMode { active })).unwrap();
    serde_json::from_value(v).unwrap()
}

fn events(rx: &Receiver<String>) -> Vec<Event> {
    rx.try_iter().map(|l| Event::decode(&l).unwrap()).collect()
}

#[test]
fn entering_releases_the_handle_and_stops_scanning() {
    let st = keyboard_state();
    let shared = Shared::default();
    shared.0.lock().unwrap().devices = vec![(FakeBackend::raw_hid_info("/dev/hidraw7"), Some(st.clone()))];
    let backend = Counting {
        inner: shared,
        enumerated: Arc::default(),
    };
    let broadcaster = Broadcaster::default();
    let mut app = App::new(Box::new(backend.clone()), broadcaster.clone());
    app.rescan(true);
    // 偽デバイスを開くと FakeState の Arc が1つ増える。閉じれば戻る
    let open_refs = Arc::strong_count(&st);
    let rx = broadcaster.subscribe();
    st.lock().unwrap().commands.clear();

    assert!(set_mode(&mut app, true).active);
    assert_eq!(Arc::strong_count(&st), open_refs - 1, "HID を手放している");
    assert_eq!(app.status().status, KeyboardState::ClosedByVialMode);
    let sent = events(&rx);
    assert!(matches!(
        sent.as_slice(),
        [
            Event::VialModeChanged(VialMode { active: true }),
            Event::KeyboardChanged(_),
            Event::DiagnosticsChanged(d),
        ] if d.hid.code.as_deref() == Some("closed_by_vial_mode")
    ));

    let scans = backend.enumerated.load(Ordering::SeqCst);
    app.rescan(false);
    app.rescan(true);
    assert_eq!(backend.enumerated.load(Ordering::SeqCst), scans, "再列挙しない");
    assert_eq!(Arc::strong_count(&st), open_refs - 1);
    assert!(st.lock().unwrap().commands.is_empty(), "何も送らない");

    // 同じ値の指定は何もしない
    assert!(set_mode(&mut app, true).active);
    assert!(events(&rx).is_empty());
}

#[test]
fn reads_and_writes_are_refused_while_active() {
    let mut env = HistoryEnv::new();
    env.apply_goto(vec![change(0, 0, 0, 0x29, 0x04)], None).unwrap();
    set_mode(&mut env.app, true);

    for request in [Request::KeymapGet, Request::HistoryList, Request::HistoryUndo] {
        assert_eq!(
            env.app.handle(request).unwrap_err().code,
            ErrorCode::VialModeActive
        );
    }
    assert_eq!(
        set_key(&mut env.app, 0, 0, 1, 0x2B, 0x05).unwrap_err().code,
        ErrorCode::VialModeActive
    );
    assert_eq!(
        apply(&mut env.app, vec![change(0, 0, 1, 0x2B, 0x05)])
            .unwrap_err()
            .code,
        ErrorCode::VialModeActive
    );
    assert_eq!(env.st.lock().unwrap().keycode(0, 0, 1), 0x05);
}

#[test]
fn leaving_reopens_and_records_external_changes_once() {
    let mut env = HistoryEnv::new();
    env.apply_goto(vec![change(0, 0, 0, 0x29, 0x04)], None).unwrap();
    set_mode(&mut env.app, true);
    env.history_events();
    // Vial で (0,0,2) を変えた
    env.st.lock().unwrap().set(0, 0, 2, 0x07);
    events(&env.rx);

    assert!(!set_mode(&mut env.app, false).active);
    assert_eq!(env.app.status().status, KeyboardState::Connected);
    let sent = events(&env.rx);
    assert!(matches!(
        sent.first(),
        Some(Event::KeyboardChanged(k)) if k.status == KeyboardState::Connected
    ));
    assert_eq!(
        sent.iter()
            .filter(|e| matches!(e, Event::HistoryChanged(_)))
            .count(),
        1
    );
    assert!(matches!(
        sent.last(),
        Some(Event::VialModeChanged(VialMode { active: false }))
    ));
    let list = env.list();
    assert_eq!(list.entries.len(), 2);
    assert_eq!(list.entries[1].source, HistorySource::External);

    // 抜けた状態でもう一度抜けても何もしない
    set_mode(&mut env.app, false);
    assert!(events(&env.rx).is_empty());
}

#[test]
fn a_failed_reopen_is_retried_on_the_next_scan() {
    let (mut app, _, st) = connected();
    set_mode(&mut app, true);
    // 抜けた瞬間は、まだ Vial が通信していて応答を読めなかったとする
    st.lock().unwrap().silent = true;
    set_mode(&mut app, false);
    assert_ne!(app.status().status, KeyboardState::Connected);

    st.lock().unwrap().silent = false;
    app.rescan(false);
    assert_eq!(app.status().status, KeyboardState::Connected);
}

#[test]
fn cli_and_agents_can_switch_and_are_audited() {
    let (mut app, _, _) = connected();
    let agent = Caller {
        interactive: false,
        ..Caller::cli_interactive()
    };
    for (caller, active) in [(Caller::cli_interactive(), true), (agent, false)] {
        let (conn, rx) = Connection::pair();
        app.dispatch(Incoming {
            conn,
            id: 1,
            request: Request::VialModeSet(VialMode { active }),
            caller,
        });
        let outcome = Response::decode(&rx.try_recv().unwrap()).unwrap().outcome;
        assert_eq!(outcome.unwrap()["active"], active);
    }
    assert_eq!(app.status().status, KeyboardState::Connected);
}
