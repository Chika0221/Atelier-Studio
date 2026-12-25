//! Windows のキー送信の対応表（USB HID usage → `SendInput` に渡す値）。
//!
//! OS を呼ばない純粋な関数なので、Linux でもテストする（`cfg(any(windows, test))`）。
//!
//! 基本は**スキャンコード**（キーの物理的な位置の番号）で送る。Linux 版が物理キーを送るのと同じ意味になり、
//! 配列（US / JIS）に応じた解釈は Windows がする。根拠は Microsoft の「Keyboard Scan Codes」の表。

use atelier_core::macros::MediaCommand;

/// 1つのキーの送り方。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Stroke {
    /// スキャンコードで送る。`extended` は `E0` 付きのキー（右 Ctrl・矢印など）。
    /// 付け忘れるとテンキーなどの別のキーになる。
    Scan { code: u16, extended: bool },
    /// 仮想キーコードで送る（スキャンコードが特殊なキーと、メディアキー）。
    Virtual { vk: u16, extended: bool },
}

const fn scan(code: u16) -> Stroke {
    Stroke::Scan {
        code,
        extended: false,
    }
}

const fn ext(code: u16) -> Stroke {
    Stroke::Scan { code, extended: true }
}

/// `0x04`（A）〜`0x45`（F12）。すべて拡張なし。
const MAIN: [u16; 0x42] = [
    0x1E, 0x30, 0x2E, 0x20, 0x12, 0x21, 0x22, 0x23, 0x17, 0x24, 0x25, 0x26, // A-L
    0x32, 0x31, 0x18, 0x19, 0x10, 0x13, 0x1F, 0x14, 0x16, 0x2F, 0x11, 0x2D, // M-X
    0x15, 0x2C, // Y Z
    0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0A, 0x0B, // 1-0
    0x1C, 0x01, 0x0E, 0x0F, 0x39, // Enter Esc Bksp Tab Space
    0x0C, 0x0D, 0x1A, 0x1B, 0x2B, 0x2B, 0x27, 0x28, 0x29, 0x33, 0x34, 0x35, // 記号（- 〜 /）
    0x3A, // Caps
    0x3B, 0x3C, 0x3D, 0x3E, 0x3F, 0x40, 0x41, 0x42, 0x43, 0x44, 0x57, 0x58, // F1-F12
];

/// `0x53`（NumLock）より後のテンキー `0x59`〜`0x63`（1〜9・0・`.`）。
const KEYPAD: [u16; 11] = [0x4F, 0x50, 0x51, 0x4B, 0x4C, 0x4D, 0x47, 0x48, 0x49, 0x52, 0x53];

/// `0x68`（F13）〜`0x73`（F24）。
const F13_F24: [u16; 12] = [
    0x64, 0x65, 0x66, 0x67, 0x68, 0x69, 0x6A, 0x6B, 0x6C, 0x6D, 0x6E, 0x76,
];

/// USB HID usage（キーボードページ）→ 送り方。送れないキーは `None`。
pub fn usage_to_stroke(usage: u8) -> Option<Stroke> {
    let stroke = match usage {
        0x04..=0x45 => scan(MAIN[usize::from(usage - 0x04)]),
        0x46 => ext(0x37),  // PrintScreen
        0x47 => scan(0x46), // ScrollLock
        // Pause は E1 で始まる特殊な並びなので仮想キー（VK_PAUSE）で送る
        0x48 => Stroke::Virtual {
            vk: 0x13,
            extended: false,
        },
        0x49 => ext(0x52), // Insert
        0x4A => ext(0x47), // Home
        0x4B => ext(0x49), // PageUp
        0x4C => ext(0x53), // Delete
        0x4D => ext(0x4F), // End
        0x4E => ext(0x51), // PageDown
        0x4F => ext(0x4D), // →
        0x50 => ext(0x4B), // ←
        0x51 => ext(0x50), // ↓
        0x52 => ext(0x48), // ↑
        // NumLock は Pause とスキャンコードが重なるので仮想キー（VK_NUMLOCK）で送る
        0x53 => Stroke::Virtual {
            vk: 0x90,
            extended: true,
        },
        0x54 => ext(0x35),  // テンキー /
        0x55 => scan(0x37), // テンキー *
        0x56 => scan(0x4A), // テンキー -
        0x57 => scan(0x4E), // テンキー +
        0x58 => ext(0x1C),  // テンキー Enter
        0x59..=0x63 => scan(KEYPAD[usize::from(usage - 0x59)]),
        0x64 => scan(0x56), // Non-US \
        0x65 => ext(0x5D),  // Application（メニュー）
        0x66 => ext(0x5E),  // Power
        0x67 => scan(0x59), // テンキー =
        0x68..=0x73 => scan(F13_F24[usize::from(usage - 0x68)]),
        0x85 => scan(0x7E), // テンキー ,
        0x87 => scan(0x73), // ろ
        0x88 => scan(0x70), // カタカナひらがな
        0x89 => scan(0x7D), // ￥
        0x8A => scan(0x79), // 変換
        0x8B => scan(0x7B), // 無変換
        0x90 => scan(0x72), // かな（LANG1）
        0x91 => scan(0x71), // 英数（LANG2）
        0xE0 => scan(0x1D), // 左 Ctrl
        0xE1 => scan(0x2A), // 左 Shift
        0xE2 => scan(0x38), // 左 Alt
        0xE3 => ext(0x5B),  // 左 Win
        0xE4 => ext(0x1D),  // 右 Ctrl
        0xE5 => scan(0x36), // 右 Shift
        0xE6 => ext(0x38),  // 右 Alt
        0xE7 => ext(0x5C),  // 右 Win
        _ => return None,
    };
    Some(stroke)
}

/// メディア・音量キー（仮想キー `VK_MEDIA_*` / `VK_VOLUME_*`）。
pub fn media_stroke(command: MediaCommand) -> Stroke {
    let vk = match command {
        MediaCommand::PlayPause => 0xB3,
        MediaCommand::Next => 0xB0,
        MediaCommand::Previous => 0xB1,
        MediaCommand::VolumeUp => 0xAF,
        MediaCommand::VolumeDown => 0xAE,
        MediaCommand::Mute => 0xAD,
    };
    Stroke::Virtual { vk, extended: true }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_named_key_can_be_sent_and_is_distinct() {
        let mut seen = Vec::new();
        for (usage, names) in atelier_core::macros::KEY_NAMES {
            let stroke = usage_to_stroke(*usage).unwrap_or_else(|| panic!("{names:?}"));
            // `\` と Non-US `#`（0x31・0x32）は同じ物理キー
            if *usage != 0x32 {
                assert!(!seen.contains(&stroke), "{names:?} が別のキーと重なる");
            }
            seen.push(stroke);
        }
    }

    /// 基本の範囲（拡張なしで 0x58 以下）は Linux のキーコードとスキャンコードが同じ番号になる。
    /// Linux 版の表（カーネル由来）と突き合わせて打ち間違いを見つける。
    #[cfg(target_os = "linux")]
    #[test]
    fn scan_codes_match_the_linux_table_in_the_common_range() {
        let mut checked = 0;
        for usage in 0..=u8::MAX {
            let (
                Some(Stroke::Scan {
                    code,
                    extended: false,
                }),
                Some(linux),
            ) = (usage_to_stroke(usage), super::super::linux::usage_to_evdev(usage))
            else {
                continue;
            };
            if linux <= 88 {
                assert_eq!(code, linux, "usage 0x{usage:02X}");
                checked += 1;
            }
        }
        assert!(checked > 80, "{checked}");
    }

    #[test]
    fn extended_flag_separates_look_alike_keys() {
        // 同じ番号でも E0 の有無で別のキー
        for (plain, extended) in [
            (0x28, 0x58),
            (0xE0, 0xE4),
            (0xE2, 0xE6),
            (0x38, 0x54),
            (0x5E, 0x4F),
        ] {
            let (
                Some(Stroke::Scan {
                    code: a,
                    extended: false,
                }),
                Some(Stroke::Scan {
                    code: b,
                    extended: true,
                }),
            ) = (usage_to_stroke(plain), usage_to_stroke(extended))
            else {
                panic!("0x{plain:02X} / 0x{extended:02X}");
            };
            assert_eq!(a, b);
        }
        assert_eq!(usage_to_stroke(0x00), None);
    }

    #[test]
    fn media_keys_are_extended_virtual_keys() {
        let vks: Vec<u16> = MediaCommand::ALL
            .into_iter()
            .map(|c| match media_stroke(c) {
                Stroke::Virtual { vk, extended: true } => vk,
                other => panic!("{c:?}: {other:?}"),
            })
            .collect();
        // VK_VOLUME_MUTE(0xAD)〜VK_MEDIA_PLAY_PAUSE(0xB3) の範囲で、重ならない
        assert!(vks.iter().all(|vk| (0xAD..=0xB3).contains(vk)));
        let mut unique = vks.clone();
        unique.sort_unstable();
        unique.dedup();
        assert_eq!(unique.len(), vks.len());
    }
}
