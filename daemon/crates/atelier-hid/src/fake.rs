//! テスト用の偽 Vial キーボード。
//!
//! vial-qmk の `raw_hid_receive` / `vial_handle_cmd` の振る舞いを、テストに要る範囲だけ真似る。
//! 状態は `Arc<Mutex<..>>` で共有するので、デバイスを `Box<dyn RawHid>` に渡した後でも
//! テスト側から EEPROM の中身や書き込み回数を確かめられる。
//!
//! 実機には一切触れない。

use std::collections::VecDeque;
use std::sync::{Arc, Mutex};

use crate::{DeviceInfo, HidBackend, HidError, REPORT_LEN, RawHid, Report};

/// 偽キーボードの中身。
#[derive(Debug, Clone)]
pub struct FakeState {
    pub via_protocol: u16,
    pub vial_protocol: u32,
    pub uid: u64,
    pub layers: u8,
    pub rows: u8,
    pub cols: u8,
    /// dynamic keymap（ビッグエンディアン、layer → row → col）。
    pub eeprom: Vec<u8>,
    pub layout_options: u32,
    /// 圧縮済みの定義。
    pub definition: Vec<u8>,
    /// `true` のあいだ set_keycode を黙って無視する（unlock 中のファームや書き込み失敗の再現）。
    pub ignore_writes: bool,
    /// この位置 `(layer, row, col)` への set_keycode だけ黙って無視する（途中のキーで書き込みに失敗する再現）。
    pub ignore_writes_to: Vec<(u8, u8, u8)>,
    /// `true` なら Vial コマンドに対応しない（素の VIA ファーム）。
    pub via_only: bool,
    /// `true` なら一切応答しない（抜けかけ・別物のデバイス）。
    pub silent: bool,
    /// set_keycode を受け取った回数。
    pub set_keycode_count: usize,
    /// 受け取った要求の先頭バイトの履歴。
    pub commands: Vec<u8>,
}

impl FakeState {
    /// 全キー `KC_NO` の偽キーボード。定義は xz 圧縮して持つ。
    pub fn new(layers: u8, rows: u8, cols: u8, vial_json: &str) -> Self {
        let mut compressed = Vec::new();
        lzma_rs::xz_compress(&mut std::io::Cursor::new(vial_json.as_bytes()), &mut compressed)
            .expect("xz 圧縮に失敗");
        Self {
            via_protocol: 9,
            vial_protocol: 6,
            uid: 0x1122_3344_5566_7788,
            layers,
            rows,
            cols,
            eeprom: vec![0; layers as usize * rows as usize * cols as usize * 2],
            layout_options: 0,
            definition: compressed,
            ignore_writes: false,
            ignore_writes_to: Vec::new(),
            via_only: false,
            silent: false,
            set_keycode_count: 0,
            commands: Vec::new(),
        }
    }

    fn offset(&self, layer: u8, row: u8, col: u8) -> Option<usize> {
        if layer >= self.layers || row >= self.rows || col >= self.cols {
            return None;
        }
        Some(((layer as usize * self.rows as usize + row as usize) * self.cols as usize + col as usize) * 2)
    }

    pub fn keycode(&self, layer: u8, row: u8, col: u8) -> u16 {
        let o = self.offset(layer, row, col).expect("範囲外");
        u16::from_be_bytes([self.eeprom[o], self.eeprom[o + 1]])
    }

    pub fn set(&mut self, layer: u8, row: u8, col: u8, keycode: u16) {
        let o = self.offset(layer, row, col).expect("範囲外");
        self.eeprom[o..o + 2].copy_from_slice(&keycode.to_be_bytes());
    }

    /// ファームの `raw_hid_receive` 相当。
    fn handle(&mut self, data: &mut Report) {
        self.commands.push(data[0]);
        match data[0] {
            0x01 => {
                data[1..3].copy_from_slice(&self.via_protocol.to_be_bytes());
            }
            0x02 if data[1] == 0x02 => {
                data[2..6].copy_from_slice(&self.layout_options.to_be_bytes());
            }
            0x04 => {
                let kc = self
                    .offset(data[1], data[2], data[3])
                    .map_or(0, |o| u16::from_be_bytes([self.eeprom[o], self.eeprom[o + 1]]));
                data[4..6].copy_from_slice(&kc.to_be_bytes());
            }
            0x05 => {
                self.set_keycode_count += 1;
                if !self.ignore_writes
                    && !self.ignore_writes_to.contains(&(data[1], data[2], data[3]))
                    && let Some(o) = self.offset(data[1], data[2], data[3])
                {
                    self.eeprom[o] = data[4];
                    self.eeprom[o + 1] = data[5];
                }
            }
            0x11 => data[1] = self.layers,
            0x12 => {
                let offset = u16::from_be_bytes([data[1], data[2]]) as usize;
                let size = data[3] as usize;
                if size <= 28 {
                    for i in 0..size {
                        data[4 + i] = self.eeprom.get(offset + i).copied().unwrap_or(0);
                    }
                }
            }
            0xFE if !self.via_only => match data[1] {
                0x00 => {
                    data.fill(0);
                    data[0..4].copy_from_slice(&self.vial_protocol.to_le_bytes());
                    data[4..12].copy_from_slice(&self.uid.to_le_bytes());
                }
                0x01 => {
                    data[0..4].copy_from_slice(&(self.definition.len() as u32).to_le_bytes());
                }
                0x02 => {
                    let page = u16::from_le_bytes([data[2], data[3]]) as usize;
                    let start = page * REPORT_LEN;
                    if start < self.definition.len() {
                        let end = (start + REPORT_LEN).min(self.definition.len());
                        data[..end - start].copy_from_slice(&self.definition[start..end]);
                    }
                }
                _ => {}
            },
            _ => data[0] = 0xFF,
        }
    }
}

/// 偽キーボードの開いたハンドル。
pub struct FakeDevice {
    state: Arc<Mutex<FakeState>>,
    pending: VecDeque<Report>,
}

impl FakeDevice {
    pub fn new(state: Arc<Mutex<FakeState>>) -> Self {
        Self {
            state,
            pending: VecDeque::new(),
        }
    }

    /// 読み残しのレポートを積む（非同期通知の混入を再現する）。
    pub fn push_stale(&mut self, report: Report) {
        self.pending.push_back(report);
    }
}

impl RawHid for FakeDevice {
    fn write_report(&mut self, report: &Report) -> Result<(), HidError> {
        let mut data = *report;
        let mut st = self.state.lock().unwrap();
        if st.silent {
            return Ok(());
        }
        st.handle(&mut data);
        self.pending.push_back(data);
        Ok(())
    }

    fn read_report(&mut self, _timeout_ms: i32) -> Result<Option<Report>, HidError> {
        Ok(self.pending.pop_front())
    }
}

/// 偽の HID 列挙。`devices` の各要素に、開いたときの状態（`None` なら権限エラー）を対応させる。
#[derive(Default)]
pub struct FakeBackend {
    pub devices: Vec<(DeviceInfo, Option<Arc<Mutex<FakeState>>>)>,
}

impl FakeBackend {
    /// usage page 0xFF60 の Vial らしいデバイス情報。
    pub fn raw_hid_info(path: &str) -> DeviceInfo {
        DeviceInfo {
            path: path.into(),
            vendor_id: 0xFEED,
            product_id: 0x0001,
            usage_page: crate::RAW_HID_USAGE_PAGE,
            usage: crate::RAW_HID_USAGE,
            manufacturer: Some("Fake".into()),
            product: Some("Fake Vial Keyboard".into()),
            serial: Some(format!("{}:0001", crate::VIAL_SERIAL_MAGIC)),
        }
    }
}

impl HidBackend for FakeBackend {
    fn enumerate(&mut self) -> Result<Vec<DeviceInfo>, HidError> {
        Ok(self.devices.iter().map(|(i, _)| i.clone()).collect())
    }

    fn open(&mut self, info: &DeviceInfo) -> Result<Box<dyn RawHid>, HidError> {
        match self.devices.iter().find(|(i, _)| i.path == info.path) {
            None => Err(HidError::NotFound),
            Some((_, None)) => Err(HidError::PermissionDenied(info.path.clone())),
            Some((_, Some(st))) => Ok(Box::new(FakeDevice::new(st.clone()))),
        }
    }
}
