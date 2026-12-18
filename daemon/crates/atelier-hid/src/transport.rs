//! 実機の HID（hidapi）。
//!
//! Linux では hidapi の hidraw バックエンドを使う。usage page / usage は sysfs の
//! report_descriptor から読まれるので、`/dev/hidrawN` を開く権限が無くても列挙はできる。
//! そのおかげで「見えるが開けない（= udev ルールが無い）」を区別できる。
//!
//! 読み取りはタイムアウト付きのブロッキング読み取りで、待つためのポーリングはしない。

use hidapi::{HidApi, HidDevice};

use crate::{DeviceInfo, HidBackend, HidError, REPORT_LEN, RawHid, Report};

pub struct HidapiBackend {
    api: HidApi,
}

impl HidapiBackend {
    pub fn new() -> Result<Self, HidError> {
        let api = HidApi::new().map_err(|e| HidError::Io(e.to_string()))?;
        Ok(Self { api })
    }
}

impl HidBackend for HidapiBackend {
    fn enumerate(&mut self) -> Result<Vec<DeviceInfo>, HidError> {
        self.api
            .refresh_devices()
            .map_err(|e| HidError::Io(e.to_string()))?;
        Ok(self
            .api
            .device_list()
            .map(|d| DeviceInfo {
                path: d.path().to_string_lossy().into_owned(),
                vendor_id: d.vendor_id(),
                product_id: d.product_id(),
                usage_page: d.usage_page(),
                usage: d.usage(),
                manufacturer: d.manufacturer_string().map(str::to_owned),
                product: d.product_string().map(str::to_owned),
                serial: d.serial_number().map(str::to_owned),
            })
            .collect())
    }

    fn open(&mut self, info: &DeviceInfo) -> Result<Box<dyn RawHid>, HidError> {
        let path = std::ffi::CString::new(info.path.clone())
            .map_err(|_| HidError::Io("デバイスパスに NUL が含まれています".into()))?;
        match self.api.open_path(&path) {
            Ok(dev) => Ok(Box::new(HidapiDevice { dev })),
            Err(e) => Err(classify_open_error(&info.path, e.to_string())),
        }
    }
}

/// 開けなかった理由を「権限が無い」とそれ以外に分ける。
///
/// hidapi のエラー文言は OS・版で違うので、同じパスを std で開いてみて ErrorKind で判断する。
/// （読み書きはしない。開いてすぐ閉じる）
fn classify_open_error(path: &str, message: String) -> HidError {
    if path.starts_with("/dev/")
        && let Err(e) = std::fs::OpenOptions::new().read(true).write(true).open(path)
        && e.kind() == std::io::ErrorKind::PermissionDenied
    {
        return HidError::PermissionDenied(path.to_owned());
    }
    if message.contains("Permission denied") || message.contains("Access is denied") {
        return HidError::PermissionDenied(path.to_owned());
    }
    HidError::Io(message)
}

struct HidapiDevice {
    dev: HidDevice,
}

impl RawHid for HidapiDevice {
    fn write_report(&mut self, report: &Report) -> Result<(), HidError> {
        // 先頭にレポート ID 0 を付ける（vial-gui `hid_send` と同じ）
        let mut buf = [0u8; REPORT_LEN + 1];
        buf[1..].copy_from_slice(report);
        let n = self.dev.write(&buf).map_err(|e| HidError::Io(e.to_string()))?;
        if n != buf.len() {
            return Err(HidError::Io(format!(
                "書き込みが途中で終わりました（{n} バイト）"
            )));
        }
        Ok(())
    }

    fn read_report(&mut self, timeout_ms: i32) -> Result<Option<Report>, HidError> {
        let mut buf = [0u8; REPORT_LEN];
        let n = self
            .dev
            .read_timeout(&mut buf, timeout_ms)
            .map_err(|e| HidError::Io(e.to_string()))?;
        if n == 0 {
            return Ok(None);
        }
        Ok(Some(buf))
    }
}
