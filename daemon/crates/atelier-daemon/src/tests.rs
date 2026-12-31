//! 偽キーボード（atelier_hid::fake）を相手に、デーモン本体の振る舞いを確かめる。実機には触れない。

use std::sync::mpsc::Receiver;
use std::sync::{Arc, Mutex};

use atelier_hid::fake::{FakeBackend, FakeState};
use atelier_hid::{DeviceInfo, HidBackend, HidError, RawHid};
use atelier_ipc::message::*;
use atelier_ipc::server::Broadcaster;
use serde_json::Value;

use crate::app::App;

mod agent_tests;
mod audio_tests;
mod macro_approval_tests;
mod popup_tests;
mod tray_tests;
mod trial_tests;
mod vial_mode_tests;

/// 2 行 × 3 列。(1,1) は配列図に無い（マトリクスにはある）。レイアウトオプション1つ（オン/オフ）。
const VIAL_JSON: &str = r#"{
    "name": "Test Board",
    "matrix": {"rows": 2, "cols": 3},
    "layouts": {
        "labels": ["Split"],
        "keymap": [
            ["0,0", "0,1", "0,2"],
            ["1,0\n\n\n0,0", {"x": -1}, "1,2\n\n\n0,1"]
        ]
    }
}"#;

/// テストから後で中身を差し替えられる HidBackend。
#[derive(Clone, Default)]
struct Shared(Arc<Mutex<FakeBackend>>);

impl HidBackend for Shared {
    fn enumerate(&mut self) -> Result<Vec<DeviceInfo>, HidError> {
        self.0.lock().unwrap().enumerate()
    }
    fn open(&mut self, info: &DeviceInfo) -> Result<Box<dyn RawHid>, HidError> {
        self.0.lock().unwrap().open(info)
    }
}

fn keyboard_state() -> Arc<Mutex<FakeState>> {
    let mut st = FakeState::new(2, 2, 3, VIAL_JSON);
    // layer 0 に A, B, C / LCTL, -, ENT
    for (i, kc) in [0x04, 0x05, 0x06, 0xE0, 0x00, 0x28].into_iter().enumerate() {
        st.set(0, (i / 3) as u8, (i % 3) as u8, kc);
    }
    st.layout_options = 1;
    Arc::new(Mutex::new(st))
}

fn app_with(devices: Vec<(DeviceInfo, Option<Arc<Mutex<FakeState>>>)>) -> (App, Shared) {
    app_with_broadcaster(devices, Broadcaster::default())
}

fn app_with_broadcaster(
    devices: Vec<(DeviceInfo, Option<Arc<Mutex<FakeState>>>)>,
    broadcaster: Broadcaster,
) -> (App, Shared) {
    let shared = Shared::default();
    shared.0.lock().unwrap().devices = devices;
    let mut app = App::new(Box::new(shared.clone()), broadcaster);
    app.rescan(true);
    (app, shared)
}

/// 繋がった状態と、繋がった**後**のイベントの受け口。
fn connected_with_events() -> (App, Arc<Mutex<FakeState>>, Receiver<String>) {
    let st = keyboard_state();
    let broadcaster = Broadcaster::default();
    let (app, _) = app_with_broadcaster(
        vec![(FakeBackend::raw_hid_info("/dev/hidraw7"), Some(st.clone()))],
        broadcaster.clone(),
    );
    assert_eq!(app.status().status, KeyboardState::Connected);
    let rx = broadcaster.subscribe();
    st.lock().unwrap().commands.clear();
    (app, st, rx)
}

/// 届いた keymap.changed を順に。
fn keymap_events(rx: &Receiver<String>) -> Vec<KeyChanged> {
    rx.try_iter()
        .filter_map(|line| match Event::decode(&line).unwrap() {
            Event::KeymapChanged(k) => Some(k),
            _ => None,
        })
        .collect()
}

fn change(layer: u8, row: u8, col: u8, keycode: u16, expected: u16) -> ApplyChange {
    ApplyChange {
        layer,
        row,
        col,
        keycode,
        expected,
    }
}

fn apply(app: &mut App, changes: Vec<ApplyChange>) -> Result<Value, ErrorBody> {
    app.handle(Request::KeymapApply(ApplyParams {
        changes,
        history_goto: None,
        ..Default::default()
    }))
}

fn kc(layer: u8, row: u8, col: u8, keycode: u16) -> KeyChanged {
    KeyChanged {
        layer,
        row,
        col,
        keycode,
    }
}

fn connected() -> (App, Shared, Arc<Mutex<FakeState>>) {
    let st = keyboard_state();
    let (app, shared) = app_with(vec![(
        FakeBackend::raw_hid_info("/dev/hidraw7"),
        Some(st.clone()),
    )]);
    assert_eq!(
        app.status().status,
        KeyboardState::Connected,
        "{:?}",
        app.status()
    );
    (app, shared, st)
}

fn set_key(
    app: &mut App,
    layer: u8,
    row: u8,
    col: u8,
    keycode: u16,
    expected: u16,
) -> Result<Value, ErrorBody> {
    app.handle(Request::KeymapSetKey(SetKeyParams {
        layer,
        row,
        col,
        keycode,
        expected,
    }))
}

#[test]
fn not_found_when_no_raw_hid() {
    // usage page が違うデバイス（普通のキーボードのインターフェースなど）は候補にしない
    let mut other = FakeBackend::raw_hid_info("/dev/hidraw0");
    other.usage_page = 0x0001;
    other.usage = 0x06;
    let (app, _) = app_with(vec![(other, Some(keyboard_state()))]);
    assert_eq!(app.status().status, KeyboardState::NotFound);
}

#[test]
fn permission_denied_is_reported() {
    let (mut app, _) = app_with(vec![(FakeBackend::raw_hid_info("/dev/hidraw3"), None)]);
    assert_eq!(app.status().status, KeyboardState::PermissionDenied);
    let diag: Diagnostics = serde_json::from_value(app.handle(Request::DiagnosticsGet).unwrap()).unwrap();
    assert_eq!(diag.hid.code.as_deref(), Some("permission_denied"));
    let err = app.handle(Request::KeymapGet).unwrap_err();
    assert_eq!(err.code, ErrorCode::NotConnected);
}

#[test]
fn via_only_firmware_is_unsupported() {
    let st = keyboard_state();
    st.lock().unwrap().via_only = true;
    let (app, _) = app_with(vec![(FakeBackend::raw_hid_info("/dev/hidraw3"), Some(st))]);
    assert_eq!(app.status().status, KeyboardState::Unsupported);
}

#[test]
fn finds_keyboard_without_vid_pid_and_reports_info() {
    // VID/PID が何であっても usage page で見つける
    let st = keyboard_state();
    let mut info = FakeBackend::raw_hid_info("/dev/hidraw9");
    info.vendor_id = 0x1234;
    info.product_id = 0xABCD;
    info.serial = None;
    let (mut app, _) = app_with(vec![(info, Some(st))]);
    let status: KeyboardStatus = serde_json::from_value(app.handle(Request::KeyboardGet).unwrap()).unwrap();
    assert_eq!(status.status, KeyboardState::Connected);
    let kb = status.keyboard.unwrap();
    assert_eq!(kb.name, "Test Board");
    assert_eq!((kb.vendor_id, kb.product_id), (0x1234, 0xABCD));
    assert_eq!(kb.vial_protocol, 6);
    assert_eq!(kb.keyboard_uid, "1122334455667788");
}

#[test]
fn keymap_get_reads_all_layers_and_layout() {
    let (mut app, _, _) = connected();
    let r: KeymapResult = serde_json::from_value(app.handle(Request::KeymapGet).unwrap()).unwrap();
    assert_eq!((r.layers, r.rows, r.cols, r.keycode_version), (2, 2, 3, 6));
    assert_eq!(r.keymap[0], vec![vec![0x04, 0x05, 0x06], vec![0xE0, 0x00, 0x28]]);
    assert_eq!(r.keymap[1], vec![vec![0; 3], vec![0; 3]]);
    assert_eq!(r.layout.keys.len(), 5);
    assert_eq!(r.layout.labels[0].name, "Split");
    assert_eq!(r.layout.choices, vec![1]);
}

#[test]
fn set_key_reads_writes_and_verifies_only_one_key() {
    let (mut app, _, st) = connected();
    let before = st.lock().unwrap().eeprom.clone();
    st.lock().unwrap().commands.clear();

    let r: SetKeyResult = serde_json::from_value(set_key(&mut app, 1, 0, 2, 0x29, 0x00).unwrap()).unwrap();
    assert_eq!(
        r,
        SetKeyResult {
            layer: 1,
            row: 0,
            col: 2,
            before: 0,
            after: 0x29,
            written: true
        }
    );

    let s = st.lock().unwrap();
    // 読む → 書く → 読み直す の順
    assert_eq!(s.commands, vec![0x04, 0x05, 0x04]);
    assert_eq!(s.set_keycode_count, 1);
    // 変わったのは目的の2バイトだけ
    let changed: Vec<usize> = (0..before.len()).filter(|&i| before[i] != s.eeprom[i]).collect();
    // layer1, row0, col2 → ((1 * 2 + 0) * 3 + 2) * 2 = 16。下位バイト（上位は 0 のまま）
    let offset = 17;
    assert_eq!(changed, vec![offset]);
    assert_eq!(s.keycode(1, 0, 2), 0x29);
}

#[test]
fn set_key_conflict_writes_nothing() {
    let (mut app, _, st) = connected();
    // GUI は 0x01 だと思っているが、実機（Vial で変えられた）は 0x04
    let err = set_key(&mut app, 0, 0, 0, 0x29, 0x01).unwrap_err();
    assert_eq!(err.code, ErrorCode::Conflict);
    let s = st.lock().unwrap();
    assert_eq!(s.set_keycode_count, 0);
    assert_eq!(s.keycode(0, 0, 0), 0x04);
}

#[test]
fn set_key_same_value_is_noop() {
    let (mut app, _, st) = connected();
    let r: SetKeyResult = serde_json::from_value(set_key(&mut app, 0, 0, 0, 0x04, 0x04).unwrap()).unwrap();
    assert!(!r.written);
    assert_eq!(st.lock().unwrap().set_keycode_count, 0);
}

#[test]
fn qk_boot_is_forbidden_for_each_keycode_version() {
    let (mut app, _, st) = connected();
    let err = set_key(&mut app, 0, 0, 0, 0x7C00, 0x04).unwrap_err();
    assert_eq!(err.code, ErrorCode::ForbiddenKeycode);
    assert_eq!(st.lock().unwrap().set_keycode_count, 0);

    // Vial プロトコル 5 のファームでは 0x5C00 が QK_BOOT
    let st5 = keyboard_state();
    st5.lock().unwrap().vial_protocol = 5;
    let (mut app5, _) = app_with(vec![(
        FakeBackend::raw_hid_info("/dev/hidraw1"),
        Some(st5.clone()),
    )]);
    let err = set_key(&mut app5, 0, 0, 0, 0x5C00, 0x04).unwrap_err();
    assert_eq!(err.code, ErrorCode::ForbiddenKeycode);
    assert_eq!(st5.lock().unwrap().set_keycode_count, 0);
    let r: KeymapResult = serde_json::from_value(app5.handle(Request::KeymapGet).unwrap()).unwrap();
    assert_eq!(r.keycode_version, 5);
}

#[test]
fn verify_failure_is_reported() {
    let (mut app, _, st) = connected();
    st.lock().unwrap().ignore_writes = true; // unlock 中のファームなど、書いても反映されない
    let err = set_key(&mut app, 0, 0, 1, 0x29, 0x05).unwrap_err();
    assert_eq!(err.code, ErrorCode::VerifyFailed);
    assert_eq!(st.lock().unwrap().keycode(0, 0, 1), 0x05);
}

#[test]
fn out_of_range_and_off_layout_keys_are_rejected() {
    let (mut app, _, st) = connected();
    assert_eq!(
        set_key(&mut app, 2, 0, 0, 4, 0).unwrap_err().code,
        ErrorCode::InvalidParams
    );
    assert_eq!(
        set_key(&mut app, 0, 2, 0, 4, 0).unwrap_err().code,
        ErrorCode::InvalidParams
    );
    assert_eq!(
        set_key(&mut app, 0, 0, 3, 4, 0).unwrap_err().code,
        ErrorCode::InvalidParams
    );
    // (1,1) はマトリクス内だが配列図に無い
    assert_eq!(
        set_key(&mut app, 0, 1, 1, 4, 0).unwrap_err().code,
        ErrorCode::InvalidParams
    );
    let s = st.lock().unwrap();
    assert_eq!(s.set_keycode_count, 0);
    assert!(s.commands.iter().all(|c| *c != 0x05));
}

#[test]
fn unplug_and_replug() {
    let (mut app, shared, st) = connected();
    let saved = shared.0.lock().unwrap().devices.clone();
    shared.0.lock().unwrap().devices.clear();
    app.rescan(false);
    assert_eq!(app.status().status, KeyboardState::NotFound);
    assert_eq!(
        app.handle(Request::KeymapGet).unwrap_err().code,
        ErrorCode::NotConnected
    );

    shared.0.lock().unwrap().devices = saved;
    app.rescan(false);
    assert_eq!(app.status().status, KeyboardState::Connected);
    drop(st);
}

#[test]
fn device_error_disconnects() {
    let (mut app, _, st) = connected();
    st.lock().unwrap().silent = true;
    let err = set_key(&mut app, 0, 0, 0, 0x29, 0x04).unwrap_err();
    assert_eq!(err.code, ErrorCode::DeviceError);
    assert_eq!(app.status().status, KeyboardState::Error);
    assert_eq!(
        st.lock().unwrap().set_keycode_count,
        0,
        "読めなかったので書いていない"
    );
}

#[test]
fn apply_writes_in_order_and_sends_event_per_written_key() {
    let (mut app, st, rx) = connected_with_events();
    let r: ApplyResult = serde_json::from_value(
        apply(
            &mut app,
            vec![
                change(0, 0, 0, 0x29, 0x04),
                change(0, 0, 1, 0x05, 0x05), // 既に同じ → 書かない
                change(1, 0, 2, 0x2A, 0x00),
            ],
        )
        .unwrap(),
    )
    .unwrap();
    assert_eq!(
        r.changes,
        vec![
            SetKeyResult {
                layer: 0,
                row: 0,
                col: 0,
                before: 0x04,
                after: 0x29,
                written: true
            },
            SetKeyResult {
                layer: 0,
                row: 0,
                col: 1,
                before: 0x05,
                after: 0x05,
                written: false
            },
            SetKeyResult {
                layer: 1,
                row: 0,
                col: 2,
                before: 0x00,
                after: 0x2A,
                written: true
            },
        ]
    );
    {
        let s = st.lock().unwrap();
        // 全件読む → (書く → 読み直す) × 書いたキーだけ
        assert_eq!(s.commands, vec![0x04, 0x04, 0x04, 0x05, 0x04, 0x05, 0x04]);
        assert_eq!(s.set_keycode_count, 2);
        assert_eq!(s.keycode(0, 0, 0), 0x29);
        assert_eq!(s.keycode(1, 0, 2), 0x2A);
    }
    // 書いたキーごとに1回（書かなかったキーは送らない）
    assert_eq!(keymap_events(&rx), vec![kc(0, 0, 0, 0x29), kc(1, 0, 2, 0x2A)]);
}

#[test]
fn apply_conflict_writes_nothing_and_lists_conflicts() {
    let (mut app, st, rx) = connected_with_events();
    // (0,0,0) は合っているが、(0,0,2) は Vial で変えられていた（GUI は 0x01 だと思っている。実機は 0x06）
    let err = apply(
        &mut app,
        vec![change(0, 0, 0, 0x29, 0x04), change(0, 0, 2, 0x2A, 0x01)],
    )
    .unwrap_err();
    assert_eq!(err.code, ErrorCode::Conflict);
    let data: ApplyConflictData = serde_json::from_value(err.data.unwrap()).unwrap();
    assert_eq!(
        data.conflicts,
        vec![KeyConflict {
            layer: 0,
            row: 0,
            col: 2,
            expected: 0x01,
            actual: 0x06
        }]
    );
    let s = st.lock().unwrap();
    assert_eq!(s.set_keycode_count, 0);
    assert_eq!(s.keycode(0, 0, 0), 0x04, "合っていたキーも書いていない");
    assert!(keymap_events(&rx).is_empty());
}

#[test]
fn apply_stops_at_verify_failure_and_reports_written_keys() {
    let (mut app, st, rx) = connected_with_events();
    st.lock().unwrap().ignore_writes_to = vec![(0, 0, 1)];
    let err = apply(
        &mut app,
        vec![
            change(0, 0, 0, 0x29, 0x04),
            change(0, 0, 1, 0x2A, 0x05), // ここで読み直しが合わない
            change(0, 0, 2, 0x2B, 0x06), // ここには来ない
        ],
    )
    .unwrap_err();
    assert_eq!(err.code, ErrorCode::VerifyFailed);
    let data: ApplyPartialData = serde_json::from_value(err.data.unwrap()).unwrap();
    assert_eq!(
        data.applied,
        vec![SetKeyResult {
            layer: 0,
            row: 0,
            col: 0,
            before: 0x04,
            after: 0x29,
            written: true
        }]
    );
    assert_eq!(
        data.failed,
        KeyLocation {
            layer: 0,
            row: 0,
            col: 1
        }
    );
    {
        let s = st.lock().unwrap();
        assert_eq!(s.set_keycode_count, 2, "3件目は書いていない");
        assert_eq!(s.keycode(0, 0, 0), 0x29, "巻き戻さない");
        assert_eq!(s.keycode(0, 0, 2), 0x06);
    }
    // 書けた分のイベントは送る
    assert_eq!(keymap_events(&rx), vec![kc(0, 0, 0, 0x29)]);
    // 通信は生きているので繋がったまま
    assert_eq!(app.status().status, KeyboardState::Connected);
}

#[test]
fn apply_rejects_bad_requests_without_touching_the_keyboard() {
    let (mut app, st, rx) = connected_with_events();
    let cases: Vec<(Vec<ApplyChange>, ErrorCode)> = vec![
        (vec![], ErrorCode::InvalidParams),
        // 同じ位置が2回
        (
            vec![change(0, 0, 0, 0x29, 0x04), change(0, 0, 0, 0x2A, 0x04)],
            ErrorCode::InvalidParams,
        ),
        // 2件目が範囲外 / 配列図に無い
        (
            vec![change(0, 0, 0, 0x29, 0x04), change(2, 0, 0, 0x29, 0)],
            ErrorCode::InvalidParams,
        ),
        (
            vec![change(0, 0, 0, 0x29, 0x04), change(0, 1, 1, 0x29, 0)],
            ErrorCode::InvalidParams,
        ),
        // 2件目が QK_BOOT
        (
            vec![change(0, 0, 0, 0x29, 0x04), change(0, 0, 1, 0x7C00, 0x05)],
            ErrorCode::ForbiddenKeycode,
        ),
    ];
    for (changes, code) in cases {
        let err = apply(&mut app, changes.clone()).unwrap_err();
        assert_eq!(err.code, code, "{changes:?}");
    }
    let s = st.lock().unwrap();
    assert!(s.commands.is_empty(), "読みも書きもしていない: {:?}", s.commands);
    assert!(keymap_events(&rx).is_empty());
}

#[test]
fn apply_device_error_disconnects() {
    let (mut app, st, rx) = connected_with_events();
    st.lock().unwrap().silent = true;
    let err = apply(&mut app, vec![change(0, 0, 0, 0x29, 0x04)]).unwrap_err();
    assert_eq!(err.code, ErrorCode::DeviceError);
    let data: ApplyPartialData = serde_json::from_value(err.data.unwrap()).unwrap();
    assert!(data.applied.is_empty());
    assert_eq!(
        data.failed,
        KeyLocation {
            layer: 0,
            row: 0,
            col: 0
        }
    );
    assert_eq!(app.status().status, KeyboardState::Error);
    assert_eq!(st.lock().unwrap().set_keycode_count, 0);
    assert!(keymap_events(&rx).is_empty());
    assert_eq!(
        apply(&mut app, vec![change(0, 0, 0, 0x29, 0x04)])
            .unwrap_err()
            .code,
        ErrorCode::NotConnected
    );
}

// ---------------------------------------------------------------------------
// 適用済みの履歴（ipc.md §4.17〜§4.21）
// ---------------------------------------------------------------------------

use crate::history::HistoryService;
use crate::macros::tests::TempDir;

/// 履歴つきで繋がった状態。イベントの受け口は繋がった後から。
struct HistoryEnv {
    app: App,
    shared: Shared,
    st: Arc<Mutex<FakeState>>,
    rx: Receiver<String>,
    /// 消えるとディレクトリが消えるので持っておく。
    _tmp: TempDir,
}

impl HistoryEnv {
    fn new() -> Self {
        let tmp = TempDir::new("app-history");
        let st = keyboard_state();
        let shared = Shared::default();
        shared.0.lock().unwrap().devices =
            vec![(FakeBackend::raw_hid_info("/dev/hidraw7"), Some(st.clone()))];
        let broadcaster = Broadcaster::default();
        let mut app = App::new(Box::new(shared.clone()), broadcaster.clone())
            .with_history(HistoryService::load(tmp.path().to_path_buf()));
        app.rescan(true);
        assert_eq!(app.status().status, KeyboardState::Connected);
        let rx = broadcaster.subscribe();
        st.lock().unwrap().commands.clear();
        Self {
            app,
            shared,
            st,
            rx,
            _tmp: tmp,
        }
    }

    fn list(&mut self) -> HistoryListResult {
        serde_json::from_value(self.app.handle(Request::HistoryList).unwrap()).unwrap()
    }

    fn mv(&mut self, req: Request) -> Result<HistoryMoveResult, ErrorBody> {
        self.app.handle(req).map(|v| serde_json::from_value(v).unwrap())
    }

    fn apply_goto(&mut self, changes: Vec<ApplyChange>, goto: Option<u64>) -> Result<Value, ErrorBody> {
        self.app.handle(Request::KeymapApply(ApplyParams {
            changes,
            history_goto: goto,
            ..Default::default()
        }))
    }

    /// 届いた history.changed の cursor を順に。
    fn history_events(&self) -> Vec<u64> {
        self.rx
            .try_iter()
            .filter_map(|line| match Event::decode(&line).unwrap() {
                Event::HistoryChanged(h) => {
                    assert_eq!(h.keyboard_uid, "1122334455667788");
                    Some(h.cursor)
                }
                _ => None,
            })
            .collect()
    }

    fn unplug(&mut self) -> Vec<(DeviceInfo, Option<Arc<Mutex<FakeState>>>)> {
        let saved = std::mem::take(&mut self.shared.0.lock().unwrap().devices);
        self.app.rescan(false);
        saved
    }
}

#[test]
fn history_records_apply_and_set_key() {
    let mut env = HistoryEnv::new();
    assert_eq!(env.list().entries.len(), 0, "最初は空（基準の1件は足さない）");

    env.apply_goto(
        vec![change(0, 0, 0, 0x29, 0x04), change(1, 0, 2, 0x2A, 0x00)],
        None,
    )
    .unwrap();
    set_key(&mut env.app, 0, 0, 1, 0x2B, 0x05).unwrap();
    // 既に同じ値（何も書いていない）なら足さない
    set_key(&mut env.app, 0, 0, 1, 0x2B, 0x2B).unwrap();

    let list = env.list();
    assert_eq!(list.keyboard_uid, "1122334455667788");
    assert_eq!(list.cursor, 2);
    assert_eq!(list.entries.len(), 2);
    let first = &list.entries[0];
    assert_eq!((first.source, first.changed_count), (HistorySource::Gui, 2));
    assert_eq!(first.summary, "2 キー（L0, L1）");
    assert_eq!(list.entries[1].summary, "L0 R0C1: 0x0005 → 0x002B");
    assert_eq!(env.history_events(), vec![1, 2]);

    // before / after は全レイヤー丸ごと
    let entry: HistoryGetResult = serde_json::from_value(
        env.app
            .handle(Request::HistoryGet(HistoryIdParams { id: 1 }))
            .unwrap(),
    )
    .unwrap();
    let HistoryChange::Keymap { before, after } = entry.entry.change;
    assert_eq!(
        before.keymap[0],
        vec![vec![0x04, 0x05, 0x06], vec![0xE0, 0x00, 0x28]]
    );
    assert_eq!(after.keymap[0][0], vec![0x29, 0x05, 0x06]);
    assert_eq!(after.keymap[1][0], vec![0x00, 0x00, 0x2A]);
    assert_eq!(
        env.app
            .handle(Request::HistoryGet(HistoryIdParams { id: 9 }))
            .unwrap_err()
            .code,
        ErrorCode::NotFound
    );
}

#[test]
fn history_undo_returns_state_and_apply_with_goto_moves_cursor() {
    let mut env = HistoryEnv::new();
    env.apply_goto(vec![change(0, 0, 0, 0x29, 0x04)], None).unwrap();
    env.apply_goto(vec![change(0, 0, 1, 0x2A, 0x05)], None).unwrap();
    env.history_events();
    let writes = env.st.lock().unwrap().set_keycode_count;

    // Undo はデーモンが書かずに、開くべき状態を返す
    let r = env.mv(Request::HistoryUndo).unwrap();
    assert_eq!(r.cursor, 1);
    assert_eq!(r.keymap.keymap[0][0], vec![0x29, 0x05, 0x06]);
    assert_eq!(r.entry.as_ref().unwrap().id, 2);
    assert!(r.external.is_none());
    assert_eq!(env.st.lock().unwrap().set_keycode_count, writes, "書いていない");
    assert_eq!(env.list().cursor, 2, "現在地も動かない");
    assert!(env.history_events().is_empty());

    // GUI が下書きとして開いて［適用］（history_goto 付き）→ 足さずに現在地を動かす
    env.apply_goto(vec![change(0, 0, 1, 0x05, 0x2A)], Some(r.cursor))
        .unwrap();
    let list = env.list();
    assert_eq!(list.cursor, 1);
    assert_eq!(list.entries.len(), 2, "Redo 側を残す");
    assert_eq!(env.history_events(), vec![1]);

    // Redo → 2 の状態。goto 0 → 一番前
    let r = env.mv(Request::HistoryRedo).unwrap();
    assert_eq!(
        (r.cursor, r.keymap.keymap[0][0].clone()),
        (2, vec![0x29, 0x2A, 0x06])
    );
    let r = env.mv(Request::HistoryGoto(HistoryIdParams { id: 0 })).unwrap();
    assert_eq!(
        (r.cursor, r.keymap.keymap[0][0].clone()),
        (0, vec![0x04, 0x05, 0x06])
    );

    // Undo の後に新しく適用したら Redo 側は捨てる
    env.apply_goto(vec![change(0, 0, 2, 0x2B, 0x06)], None).unwrap();
    let list = env.list();
    assert_eq!(list.entries.iter().map(|e| e.id).collect::<Vec<_>>(), [1, 3]);
    assert_eq!(list.cursor, 3);
    assert_eq!(
        env.mv(Request::HistoryRedo).unwrap_err().code,
        ErrorCode::NotFound
    );
}

#[test]
fn history_undo_records_external_change_first() {
    let mut env = HistoryEnv::new();
    env.apply_goto(vec![change(0, 0, 0, 0x29, 0x04)], None).unwrap();
    env.history_events();
    // Vial で (0,0,2) を変えられた
    env.st.lock().unwrap().set(0, 0, 2, 0x07);

    let r = env.mv(Request::HistoryUndo).unwrap();
    let ext = r.external.unwrap();
    assert_eq!(ext.source, HistorySource::External);
    assert_eq!(ext.summary, "外部変更 L0 R0C2: 0x0006 → 0x0007");
    // 戻す先は外部変更の前（= 1 の後）
    assert_eq!(r.cursor, 1);
    assert_eq!(r.keymap.keymap[0][0], vec![0x29, 0x05, 0x06]);
    assert_eq!(env.history_events(), vec![2]);
}

#[test]
fn history_imports_external_change_on_replug() {
    let mut env = HistoryEnv::new();
    env.apply_goto(vec![change(0, 0, 0, 0x29, 0x04)], None).unwrap();
    env.history_events();

    // 抜いている間に、もう1台の PC で変えられた
    let saved = env.unplug();
    env.st.lock().unwrap().set(1, 1, 0, 0x2C);
    env.shared.0.lock().unwrap().devices = saved;
    env.app.rescan(false);
    assert_eq!(env.app.status().status, KeyboardState::Connected);

    let list = env.list();
    assert_eq!(list.entries.len(), 2);
    assert_eq!(list.entries[1].source, HistorySource::External);
    assert_eq!(list.entries[1].changes[0].layer, 1);
    assert_eq!(env.history_events(), vec![2]);

    // 変わっていなければ挿し直しても足さない
    let saved = env.unplug();
    env.shared.0.lock().unwrap().devices = saved;
    env.app.rescan(false);
    assert_eq!(env.list().entries.len(), 2);
    assert!(env.history_events().is_empty());
}

#[test]
fn history_imports_external_change_on_daemon_start() {
    let tmp = TempDir::new("app-history-start");
    let path = tmp.path().to_path_buf();
    {
        let st = keyboard_state();
        let shared = Shared::default();
        shared.0.lock().unwrap().devices =
            vec![(FakeBackend::raw_hid_info("/dev/hidraw7"), Some(st.clone()))];
        let mut app = App::new(Box::new(shared.clone()), Broadcaster::default())
            .with_history(HistoryService::load(path.clone()));
        app.rescan(true);
        app.handle(Request::KeymapApply(ApplyParams {
            changes: vec![change(0, 0, 0, 0x29, 0x04)],
            history_goto: None,
            ..Default::default()
        }))
        .unwrap();
    }
    // デーモンを止めている間に Vial で (0,0,0) が戻され、起動し直した
    let st = keyboard_state(); // (0,0,0) = 0x04
    let shared = Shared::default();
    shared.0.lock().unwrap().devices = vec![(FakeBackend::raw_hid_info("/dev/hidraw7"), Some(st))];
    let mut app = App::new(Box::new(shared), Broadcaster::default()).with_history(HistoryService::load(path));
    app.rescan(true);
    let list: HistoryListResult = serde_json::from_value(app.handle(Request::HistoryList).unwrap()).unwrap();
    assert_eq!(list.entries.len(), 2, "ファイルから読んだ1件 + 外部変更");
    assert_eq!(list.entries[1].summary, "外部変更 L0 R0C0: 0x0029 → 0x0004");
    drop(tmp);
}

#[test]
fn history_is_separated_by_keyboard_uid() {
    let mut env = HistoryEnv::new();
    env.apply_goto(vec![change(0, 0, 0, 0x29, 0x04)], None).unwrap();

    // 別のキーボード（UID 違い）に挿し替えた
    env.unplug();
    let other = keyboard_state();
    other.lock().unwrap().uid = 0xAAAA_BBBB_CCCC_DDDD;
    env.shared.0.lock().unwrap().devices = vec![(FakeBackend::raw_hid_info("/dev/hidraw8"), Some(other))];
    env.app.rescan(false);
    let list = env.list();
    assert_eq!(list.keyboard_uid, "aaaabbbbccccdddd");
    assert!(list.entries.is_empty());
    assert_eq!(
        env.mv(Request::HistoryUndo).unwrap_err().code,
        ErrorCode::NotFound
    );
}

#[test]
fn history_records_partial_apply_but_not_device_errors() {
    let mut env = HistoryEnv::new();
    env.st.lock().unwrap().ignore_writes_to = vec![(0, 0, 1)];
    env.apply_goto(
        vec![change(0, 0, 0, 0x29, 0x04), change(0, 0, 1, 0x2A, 0x05)],
        None,
    )
    .unwrap_err();
    let list = env.list();
    assert_eq!(list.entries.len(), 1, "書けた分（1キー）は記録する");
    assert_eq!(list.entries[0].changed_count, 1);

    env.st.lock().unwrap().silent = true;
    let err = env
        .apply_goto(vec![change(0, 0, 2, 0x2B, 0x06)], None)
        .unwrap_err();
    assert_eq!(err.code, ErrorCode::DeviceError);
    assert_eq!(
        env.app.handle(Request::HistoryList).unwrap_err().code,
        ErrorCode::NotConnected
    );
}

#[test]
fn history_requests_need_a_keyboard_and_history() {
    let mut env = HistoryEnv::new();
    env.unplug();
    for req in [
        Request::HistoryList,
        Request::HistoryUndo,
        Request::HistoryGet(HistoryIdParams { id: 1 }),
    ] {
        assert_eq!(env.app.handle(req).unwrap_err().code, ErrorCode::NotConnected);
    }
    // 履歴を持たない App（テスト用）は internal
    let (mut app, _, _) = connected();
    assert_eq!(
        app.handle(Request::HistoryList).unwrap_err().code,
        ErrorCode::Internal
    );
}
