//! 偽キーボードを相手に VIA / Vial の往復を確かめる。

use std::sync::{Arc, Mutex};

use atelier_hid::fake::{FakeDevice, FakeState};
use atelier_hid::{HidError, via, vial};

const SAMPLE_JSON: &str = include_str!("fixtures/sample_vial.json");
/// Python の `lzma.compress`（vial-qmk のビルドと同じ。xz 形式・CRC64）で作った圧縮済み定義。
const SAMPLE_XZ: &[u8] = include_bytes!("fixtures/sample_vial.json.xz");

fn device(state: FakeState) -> (Arc<Mutex<FakeState>>, FakeDevice) {
    let st = Arc::new(Mutex::new(state));
    let dev = FakeDevice::new(st.clone());
    (st, dev)
}

#[test]
fn decompress_python_xz() {
    let out = vial::decompress(SAMPLE_XZ).unwrap();
    assert_eq!(std::str::from_utf8(&out).unwrap(), SAMPLE_JSON);
}

#[test]
fn reads_definition_in_pages() {
    let mut state = FakeState::new(2, 2, 3, SAMPLE_JSON);
    // ファーム実物と同じ形式（Python の xz）を載せる。32 バイトをまたぐ長さであること。
    state.definition = SAMPLE_XZ.to_vec();
    assert!(state.definition.len() > 32);
    let (_st, mut dev) = device(state);

    let id = vial::get_keyboard_id(&mut dev).unwrap();
    assert_eq!(id.vial_protocol, 6);
    assert_eq!(id.uid, 0x1122_3344_5566_7788);
    let json = vial::get_definition(&mut dev).unwrap();
    assert_eq!(json, SAMPLE_JSON);
}

#[test]
fn reads_keymap_buffer_across_chunks() {
    // 4 レイヤー × 2 × 3 × 2 バイト = 48 バイト → 28 + 20 の 2 回
    let mut state = FakeState::new(4, 2, 3, SAMPLE_JSON);
    for (i, b) in state.eeprom.iter_mut().enumerate() {
        *b = i as u8;
    }
    let expected = state.eeprom.clone();
    let (st, mut dev) = device(state);

    assert_eq!(via::get_layer_count(&mut dev).unwrap(), 4);
    let buf = via::read_keymap_buffer(&mut dev, expected.len()).unwrap();
    assert_eq!(buf, expected);
    let gets = st
        .lock()
        .unwrap()
        .commands
        .iter()
        .filter(|c| **c == via::CMD_GET_BUFFER)
        .count();
    assert_eq!(gets, 2);
}

#[test]
fn get_and_set_keycode() {
    let (st, mut dev) = device(FakeState::new(2, 2, 3, SAMPLE_JSON));
    via::set_keycode(&mut dev, 1, 1, 2, 0x0029).unwrap();
    assert_eq!(st.lock().unwrap().keycode(1, 1, 2), 0x0029);
    assert_eq!(via::get_keycode(&mut dev, 1, 1, 2).unwrap(), 0x0029);
    assert_eq!(via::get_protocol_version(&mut dev).unwrap(), 9);
}

#[test]
fn stale_reports_are_drained_before_request() {
    let (_st, mut dev) = device(FakeState::new(1, 1, 1, SAMPLE_JSON));
    // 前の要求の応答や非同期通知が読み残っていても取り違えない
    let mut stale = [0u8; 32];
    stale[0] = 0xC2;
    dev.push_stale(stale);
    assert_eq!(via::get_layer_count(&mut dev).unwrap(), 1);
}

#[test]
fn via_only_firmware_is_rejected() {
    let mut state = FakeState::new(1, 1, 1, SAMPLE_JSON);
    state.via_only = true;
    let (_st, mut dev) = device(state);
    assert!(matches!(
        vial::get_keyboard_id(&mut dev),
        Err(HidError::Protocol(_))
    ));
}

#[test]
fn silent_device_times_out() {
    let mut state = FakeState::new(1, 1, 1, SAMPLE_JSON);
    state.silent = true;
    let (_st, mut dev) = device(state);
    assert_eq!(via::get_layer_count(&mut dev), Err(HidError::Timeout));
}
