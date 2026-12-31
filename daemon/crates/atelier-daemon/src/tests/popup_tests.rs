//! いつポップアップを出すか。偽キーボードと、記録するだけのポップアップを使う。

use atelier_core::popup::PopupMessage;

use super::*;
use crate::popup::Popup;

/// 出した文を記録する偽物。
#[derive(Clone, Default)]
struct Recording(Arc<Mutex<Vec<String>>>);

impl Popup for Recording {
    fn show(&mut self, message: PopupMessage) {
        self.0.lock().unwrap().push(message.text());
    }
}

impl Recording {
    /// 前に取り出した後の分。
    fn take(&self) -> Vec<String> {
        std::mem::take(&mut self.0.lock().unwrap())
    }
}

const CONNECTED: &str = "Test Board を接続しました";
const REMOVED: &str = "Test Board を取り外しました";

type Devices = Vec<(DeviceInfo, Option<Arc<Mutex<FakeState>>>)>;

fn start(devices: Devices) -> (App, Shared, Recording) {
    let shared = Shared::default();
    shared.0.lock().unwrap().devices = devices;
    let popup = Recording::default();
    let mut app =
        App::new(Box::new(shared.clone()), Broadcaster::default()).with_popup(Box::new(popup.clone()));
    app.rescan(true);
    (app, shared, popup)
}

fn device(path: &str, state: &Arc<Mutex<FakeState>>) -> Devices {
    vec![(FakeBackend::raw_hid_info(path), Some(state.clone()))]
}

fn plug(app: &mut App, shared: &Shared, devices: Devices) {
    shared.0.lock().unwrap().devices = devices;
    app.rescan(false);
}

/// 通信を失敗させて、切断扱いにする。
fn break_communication(app: &mut App, st: &Arc<Mutex<FakeState>>) {
    st.lock().unwrap().silent = true;
    set_key(app, 0, 0, 0, 0x29, 0x04).unwrap_err();
    assert_eq!(app.status().status, KeyboardState::Error);
}

/// 配列図のキーの (x, y)。配列図が無ければ `None`。
type Positions = Option<Vec<(f64, f64)>>;

/// 出した表示内容の配列図を、キーの (x, y) にして返す。
#[derive(Clone, Default)]
struct Diagrams(Arc<Mutex<Vec<Positions>>>);

impl Popup for Diagrams {
    fn show(&mut self, message: PopupMessage) {
        let PopupMessage::Connection { layout, .. } = message;
        let keys = layout.map(|keys| keys.iter().map(|k| (k.x, k.y)).collect());
        self.0.lock().unwrap().push(keys);
    }
}

fn diagram_of(st: &Arc<Mutex<FakeState>>) -> Positions {
    let popup = Diagrams::default();
    let shared = Shared::default();
    shared.0.lock().unwrap().devices = device("/dev/hidraw7", st);
    let mut app = App::new(Box::new(shared), Broadcaster::default()).with_popup(Box::new(popup.clone()));
    app.rescan(true);
    assert_eq!(app.status().status, KeyboardState::Connected);
    popup.0.lock().unwrap().remove(0)
}

#[test]
fn connected_message_carries_the_visible_layout() {
    // 選択肢 0 は1キー、選択肢 1 は離れた場所の2キー
    let json = r#"{"matrix":{"rows":2,"cols":3},"layouts":{"labels":["Split"],"keymap":[
        ["0,0","0,1\n\n\n0,0"], [{"y":2},"0,1\n\n\n0,1","0,2\n\n\n0,1"]]}}"#;
    let st = Arc::new(Mutex::new(FakeState::new(1, 2, 3, json)));
    assert_eq!(diagram_of(&st), Some(vec![(0.0, 0.0), (1.0, 0.0)]));
    st.lock().unwrap().layout_options = 1;
    // 選んだ選択肢は、選択肢 0 の場所に寄る
    assert_eq!(diagram_of(&st), Some(vec![(0.0, 0.0), (1.0, 0.0), (2.0, 0.0)]));
}

#[test]
fn unusable_layout_is_sent_without_a_diagram() {
    let mut state = FakeState::new(
        1,
        1,
        2,
        r#"{"matrix":{"rows":1,"cols":2},"layouts":{"keymap":[["0,0",{"x":90},"0,1"]]}}"#,
    );
    state.uid = 3;
    assert_eq!(diagram_of(&Arc::new(Mutex::new(state))), None);
}

#[test]
fn announces_at_start_unplug_and_replug() {
    let st = keyboard_state();
    let (mut app, shared, popup) = start(device("/dev/hidraw7", &st));
    assert_eq!(popup.take(), [CONNECTED]);
    app.rescan(false);
    app.rescan(true);
    assert!(popup.take().is_empty());

    plug(&mut app, &shared, Vec::new());
    app.rescan(false);
    assert_eq!(popup.take(), [REMOVED]);

    // 挿し直して path が変わっても、一度消えたのを見ていれば出る
    plug(&mut app, &shared, device("/dev/hidraw8", &st));
    assert_eq!(popup.take(), [CONNECTED]);
}

#[test]
fn reconnecting_after_a_communication_error_is_silent() {
    let st = keyboard_state();
    let (mut app, _, popup) = start(device("/dev/hidraw7", &st));
    popup.take();
    break_communication(&mut app, &st);
    st.lock().unwrap().silent = false;
    app.rescan(false);
    assert_eq!(app.status().status, KeyboardState::Connected);
    assert!(popup.take().is_empty());
}

#[test]
fn removal_noticed_by_a_communication_error_is_announced_once() {
    let st = keyboard_state();
    let (mut app, shared, popup) = start(device("/dev/hidraw7", &st));
    popup.take();
    break_communication(&mut app, &st);
    assert!(popup.take().is_empty());
    // エラーで候補の記録が消えているので、空の一覧は「変化なし」に見える
    plug(&mut app, &shared, Vec::new());
    app.rescan(false);
    assert_eq!(popup.take(), [REMOVED]);
}

#[test]
fn vial_mode_alone_is_silent_and_shows_the_difference_afterwards() {
    let st = keyboard_state();
    let (mut app, shared, popup) = start(device("/dev/hidraw7", &st));
    popup.take();
    let mode = |app: &mut App, active| app.set_vial_mode(active, Caller::gui()).unwrap();
    mode(&mut app, true);
    app.rescan(false);
    mode(&mut app, false);
    assert!(popup.take().is_empty());

    mode(&mut app, true);
    plug(&mut app, &shared, Vec::new());
    assert!(popup.take().is_empty());
    mode(&mut app, false);
    assert_eq!(popup.take(), [REMOVED]);
}

#[test]
fn swapping_keyboards_ends_with_connected() {
    let st = keyboard_state();
    let other = keyboard_state();
    other.lock().unwrap().uid = 2;
    // 同じ場所のまま別物になる（Vialモード中の差し替え）
    let (mut app, shared, popup) = start(device("/dev/hidraw7", &st));
    popup.take();
    app.set_vial_mode(true, Caller::gui()).unwrap();
    shared.0.lock().unwrap().devices = device("/dev/hidraw7", &other);
    app.set_vial_mode(false, Caller::gui()).unwrap();
    assert_eq!(popup.take(), [CONNECTED]);

    // 場所も変わる
    plug(&mut app, &shared, device("/dev/hidraw9", &st));
    assert_eq!(popup.take(), [REMOVED, CONNECTED]);
}

#[test]
fn same_keyboard_at_a_new_path_is_silent() {
    let st = keyboard_state();
    let (mut app, shared, popup) = start(device("/dev/hidraw7", &st));
    popup.take();
    plug(&mut app, &shared, device("/dev/hidraw8", &st));
    assert!(popup.take().is_empty());
    // 新しい場所を覚えている
    plug(&mut app, &shared, Vec::new());
    assert_eq!(popup.take(), [REMOVED]);
}

#[test]
fn keyboards_that_cannot_be_opened_are_silent() {
    let (mut app, shared, popup) = start(vec![(FakeBackend::raw_hid_info("/dev/hidraw3"), None)]);
    app.rescan(false);
    plug(&mut app, &shared, Vec::new());
    assert!(popup.take().is_empty());
}
