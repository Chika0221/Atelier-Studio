//! Raw HID（usage page `0xFF60` / usage `0x61`）の抽象化と、VIA / Vial プロトコル。
//!
//! - [`RawHid`] / [`HidBackend`]: HID デバイスの trait。実機は [`transport`]（hidapi）、
//!   テストは [`fake`] の偽キーボードを使う
//! - [`protocol`]: 32 バイト固定の要求 → 応答の往復
//! - [`via`]: VIA dynamic keymap（`0x01`, `0x02`, `0x04`, `0x05`, `0x11`, `0x12`）
//! - [`vial`]: Vial 固有（`0xFE` 系: キーボード ID・定義の取得）
//!
//! この crate は `atelier-core` を知らない（docs/directory-structure.md §3.1）。

pub mod fake;
pub mod protocol;
#[cfg(feature = "hidapi")]
pub mod transport;
pub mod via;
pub mod vial;

use thiserror::Error;

/// Raw HID のレポート長。VIA / Vial とも 32 バイト固定。
pub const REPORT_LEN: usize = 32;

/// VIA / Vial が使う Raw HID の usage page。
pub const RAW_HID_USAGE_PAGE: u16 = 0xFF60;
/// VIA / Vial が使う Raw HID の usage。
pub const RAW_HID_USAGE: u16 = 0x61;
/// Vial ファームが USB のシリアル番号に埋め込む印（vial-gui `util.py` の `VIAL_SERIAL_NUMBER_MAGIC`）。
pub const VIAL_SERIAL_MAGIC: &str = "vial:f64c2b3c";

/// 32 バイトのレポート。
pub type Report = [u8; REPORT_LEN];

#[derive(Debug, Error, Clone, PartialEq, Eq)]
pub enum HidError {
    #[error("デバイスが見つかりません")]
    NotFound,
    #[error("デバイスを開く権限がありません（udev ルールを確認してください）: {0}")]
    PermissionDenied(String),
    #[error("デバイスから応答がありません")]
    Timeout,
    #[error("HID の入出力に失敗しました: {0}")]
    Io(String),
    #[error("プロトコルの応答が不正です: {0}")]
    Protocol(String),
}

/// 見つかった HID インターフェース1つ。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DeviceInfo {
    /// OS のデバイスパス（Linux なら `/dev/hidrawN`）。開くときの鍵。
    pub path: String,
    pub vendor_id: u16,
    pub product_id: u16,
    pub usage_page: u16,
    pub usage: u16,
    pub manufacturer: Option<String>,
    pub product: Option<String>,
    pub serial: Option<String>,
}

impl DeviceInfo {
    /// VIA / Vial の Raw HID インターフェースか（vial-gui `util.py` の `is_rawhid` と同じ条件）。
    pub fn is_raw_hid(&self) -> bool {
        self.usage_page == RAW_HID_USAGE_PAGE && self.usage == RAW_HID_USAGE
    }

    /// シリアル番号に Vial の印があるか。
    ///
    /// vial-gui はこれでキーボードを見分けるが、本アプリは usage page で探して
    /// Vial のコマンドに応答するかで確かめる（シリアルは表示の参考にだけ使う）。
    pub fn has_vial_serial(&self) -> bool {
        self.serial
            .as_deref()
            .is_some_and(|s| s.contains(VIAL_SERIAL_MAGIC))
    }
}

/// 開いた Raw HID デバイス。
pub trait RawHid: Send {
    /// 32 バイトのレポートを送る（レポート ID は実装側で付ける）。
    fn write_report(&mut self, report: &Report) -> Result<(), HidError>;
    /// 1 レポート読む。`timeout_ms` 以内に来なければ `Ok(None)`。
    fn read_report(&mut self, timeout_ms: i32) -> Result<Option<Report>, HidError>;
}

/// HID デバイスの列挙と、開く口。
pub trait HidBackend: Send {
    fn enumerate(&mut self) -> Result<Vec<DeviceInfo>, HidError>;
    fn open(&mut self, info: &DeviceInfo) -> Result<Box<dyn RawHid>, HidError>;
}
