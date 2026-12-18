//! キーコードのバージョンと、書き込みを禁じるキーコード。
//!
//! # キーコードのバージョン差（根拠）
//!
//! QMK は 0.19 でキーコードの番号を振り直した。Vial はこれを Vial プロトコル 6 で取り込んでいて、
//! vial-gui は `keycodes/keycodes.py` の `Keycode.serialize` / `resolve` で
//! `protocol == 6` なら `keycodes_v6`、それ以外は `keycodes_v5` の表を使う。
//! （vial-qmk の `quantum/vial.h`: `#define VIAL_PROTOCOL_VERSION ((uint32_t)0x00000006)`）
//!
//! - 基本キー（`KC_A` = 0x04 など 0x00〜0xFF の大半）は v5 / v6 で同じ番号
//! - レイヤーキー・`QK_BOOT`・マウスキーなどは番号が違う
//!   - 例: `QK_BOOT` は v5 で 0x5C00、v6 で 0x7C00
//!   - 例: `MO(n)` の基点 `QK_MOMENTARY` は v5 で 0x5100、v6 で 0x5220
//!
//! GUI の表示名の表は Dart 側（`lib/core/keyboard/keycodes.dart`）が持つ。デーモンは
//! 「どちらの表で読むべきか」を [`KeycodeVersion`] として GUI に伝え、書き込み時の安全判定だけをする。

/// キーコード表のバージョン。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum KeycodeVersion {
    /// QMK 0.19 より前の番号（Vial プロトコル 5 以下）。
    V5,
    /// QMK 0.19 以降の番号（Vial プロトコル 6 以上）。
    V6,
}

impl KeycodeVersion {
    /// Vial プロトコルのバージョンから決める。
    ///
    /// vial-gui は `== 6` で判定しているが、7 以降が出たときに v5 扱いにすると番号を取り違えて
    /// 危険なので、ここでは `>= 6` を v6 とする。
    pub fn from_vial_protocol(vial_protocol: u32) -> Self {
        if vial_protocol >= 6 { Self::V6 } else { Self::V5 }
    }

    /// IPC に載せるときの数値（5 / 6）。
    pub fn as_number(self) -> u8 {
        match self {
            Self::V5 => 5,
            Self::V6 => 6,
        }
    }

    /// ブートローダーへ入るキー（`QK_BOOT`）の番号。
    pub fn qk_boot(self) -> u16 {
        match self {
            Self::V5 => 0x5C00,
            Self::V6 => 0x7C00,
        }
    }
}

/// このアプリから書き込みを拒否するキーコードか。
///
/// `QK_BOOT` を置くと、押した瞬間にキーボードがブートローダーに入って打てなくなる。
/// vial-gui はこれを書くときだけ Vial の unlock（物理キーの長押し）を要求している
/// （`protocol/keyboard_comm.py` の `set_key`: `if code == RESET_KEYCODE: Unlocker.unlock(self)`）。
/// 本アプリは unlock の UI を持たないので、そもそも書かせない。必要なら Vial 公式アプリを使う。
pub fn is_forbidden(version: KeycodeVersion, keycode: u16) -> bool {
    keycode == version.qk_boot()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn version_from_protocol() {
        assert_eq!(KeycodeVersion::from_vial_protocol(0), KeycodeVersion::V5);
        assert_eq!(KeycodeVersion::from_vial_protocol(5), KeycodeVersion::V5);
        assert_eq!(KeycodeVersion::from_vial_protocol(6), KeycodeVersion::V6);
        assert_eq!(KeycodeVersion::from_vial_protocol(7), KeycodeVersion::V6);
    }

    #[test]
    fn qk_boot_is_forbidden_per_version() {
        assert!(is_forbidden(KeycodeVersion::V6, 0x7C00));
        assert!(!is_forbidden(KeycodeVersion::V6, 0x5C00));
        assert!(is_forbidden(KeycodeVersion::V5, 0x5C00));
        assert!(!is_forbidden(KeycodeVersion::V5, 0x0004));
    }
}
