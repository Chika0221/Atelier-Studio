//! Vial キーボードを探して繋ぐ。
//!
//! - VID/PID では決め打ちしない。Raw HID の usage page `0xFF60` / usage `0x61` のインターフェースを
//!   全部候補にし、Vial のコマンド（`0xFE 0x00` get_keyboard_id）に応答したものを使う
//! - シリアル番号に Vial の印（`vial:f64c2b3c`）があるものを先に試す（vial-gui と同じ目印）
//! - 繋いだら、VIA プロトコル・Vial の定義（vial.json）・レイヤー数を読んでおく。
//!   定義はファームに焼かれた固定値なので繋いでいる間は持ち続けてよい。キーマップは持たない（正は EEPROM）

use atelier_core::keycode::KeycodeVersion;
use atelier_core::layout::VialDefinition;
use atelier_hid::{DeviceInfo, HidBackend, HidError, RawHid, via, vial};
use atelier_ipc::message::{KeyboardInfo, KeyboardState, KeyboardStatus};

/// 繋がっているキーボード。
pub struct ConnectedKeyboard {
    pub info: DeviceInfo,
    pub dev: Box<dyn RawHid>,
    pub definition: VialDefinition,
    pub via_protocol: u16,
    pub vial_protocol: u32,
    pub uid: u64,
    pub layers: u8,
}

impl ConnectedKeyboard {
    /// Vial のキーボード UID（16桁の hex。ipc.md §4.4 の `keyboard_uid`、履歴を分ける鍵）。
    pub fn uid_hex(&self) -> String {
        format!("{:016x}", self.uid)
    }

    pub fn keycode_version(&self) -> KeycodeVersion {
        KeycodeVersion::from_vial_protocol(self.vial_protocol)
    }

    pub fn to_info(&self) -> KeyboardInfo {
        let name = self
            .definition
            .name
            .clone()
            .or_else(|| self.info.product.clone())
            .unwrap_or_else(|| "Vial キーボード".into());
        KeyboardInfo {
            name,
            manufacturer: self.info.manufacturer.clone(),
            product: self.info.product.clone(),
            vendor_id: self.info.vendor_id,
            product_id: self.info.product_id,
            path: self.info.path.clone(),
            via_protocol: self.via_protocol,
            vial_protocol: self.vial_protocol,
            keyboard_uid: self.uid_hex(),
        }
    }

    pub fn status(&self) -> KeyboardStatus {
        KeyboardStatus {
            status: KeyboardState::Connected,
            message: None,
            keyboard: Some(self.to_info()),
        }
    }
}

/// 探した結果。
pub enum Discovery {
    Connected(Box<ConnectedKeyboard>),
    /// 繋げなかった。理由つき。
    Failed(KeyboardStatus),
}

fn failed(status: KeyboardState, message: impl Into<String>) -> KeyboardStatus {
    KeyboardStatus {
        status,
        message: Some(message.into()),
        keyboard: None,
    }
}

/// usage page 0xFF60 の候補（Vial の印があるものを先に）。
pub fn candidates(backend: &mut dyn HidBackend) -> Result<Vec<DeviceInfo>, HidError> {
    let mut list: Vec<DeviceInfo> = backend
        .enumerate()?
        .into_iter()
        .filter(DeviceInfo::is_raw_hid)
        .collect();
    list.sort_by_key(|d| !d.has_vial_serial());
    list.dedup_by(|a, b| a.path == b.path);
    Ok(list)
}

/// 1 台を開いて Vial として読めるか試す。
fn probe(
    backend: &mut dyn HidBackend,
    info: &DeviceInfo,
) -> Result<ConnectedKeyboard, (KeyboardState, String)> {
    let mut dev = backend.open(info).map_err(|e| match e {
        HidError::PermissionDenied(_) => (
            KeyboardState::PermissionDenied,
            format!(
                "{} を開けません。udev ルールを確認してください（docs/linux-setup.md）",
                info.path
            ),
        ),
        other => (
            KeyboardState::Error,
            format!("{} を開けません: {other}", info.path),
        ),
    })?;

    let id = vial::get_keyboard_id(dev.as_mut()).map_err(|e| match e {
        HidError::Protocol(m) => (KeyboardState::Unsupported, format!("{}: {m}", info.path)),
        other => (KeyboardState::Error, format!("{}: {other}", info.path)),
    })?;
    let io = |e: HidError| (KeyboardState::Error, format!("{}: {e}", info.path));
    let via_protocol = via::get_protocol_version(dev.as_mut()).map_err(io)?;
    let json = vial::get_definition(dev.as_mut()).map_err(io)?;
    let definition = VialDefinition::parse(&json).map_err(|e| {
        (
            KeyboardState::Error,
            format!("{}: vial.json を解釈できません: {e}", info.path),
        )
    })?;
    let layers = via::get_layer_count(dev.as_mut()).map_err(io)?;
    if layers == 0 {
        return Err((
            KeyboardState::Error,
            format!("{}: レイヤー数が 0 です", info.path),
        ));
    }

    Ok(ConnectedKeyboard {
        info: info.clone(),
        dev,
        definition,
        via_protocol,
        vial_protocol: id.vial_protocol,
        uid: id.uid,
        layers,
    })
}

/// 候補を順に試し、最初に繋がったものを返す。
pub fn discover(backend: &mut dyn HidBackend) -> Discovery {
    let list = match candidates(backend) {
        Ok(l) => l,
        Err(e) => {
            return Discovery::Failed(failed(KeyboardState::Error, format!("HID を列挙できません: {e}")));
        }
    };
    if list.is_empty() {
        return Discovery::Failed(failed(
            KeyboardState::NotFound,
            "Vial キーボード（usage page 0xFF60）が見つかりません",
        ));
    }

    // 失敗の理由は「権限が無い」を最優先で伝える（udev を入れれば直るので）
    let mut best: Option<(KeyboardState, String)> = None;
    let rank = |s: KeyboardState| match s {
        KeyboardState::PermissionDenied => 3,
        KeyboardState::Error => 2,
        KeyboardState::Unsupported => 1,
        _ => 0,
    };
    for info in &list {
        match probe(backend, info) {
            Ok(kb) => {
                log::info!(
                    "キーボードに繋ぎました: {} (VID={:04X} PID={:04X} Vial={} VIA={})",
                    info.path,
                    info.vendor_id,
                    info.product_id,
                    kb.vial_protocol,
                    kb.via_protocol
                );
                return Discovery::Connected(Box::new(kb));
            }
            Err((state, msg)) => {
                log::debug!("候補 {} は使えません: {msg}", info.path);
                if best.as_ref().is_none_or(|(s, _)| rank(state) > rank(*s)) {
                    best = Some((state, msg));
                }
            }
        }
    }
    let (state, msg) = best.expect("候補は1つ以上ある");
    Discovery::Failed(failed(state, msg))
}
