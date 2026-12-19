//! 偽キーボード（atelier_hid::fake）を相手に、デーモン本体の振る舞いを確かめる。実機には触れない。

use std::sync::mpsc::Receiver;
use std::sync::{Arc, Mutex};

use atelier_hid::fake::{FakeBackend, FakeState};
use atelier_hid::{DeviceInfo, HidBackend, HidError, RawHid};
use atelier_ipc::message::*;
use atelier_ipc::server::Broadcaster;
use serde_json::Value;

use crate::app::App;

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
    app.handle(Request::KeymapApply(ApplyParams { changes }))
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
