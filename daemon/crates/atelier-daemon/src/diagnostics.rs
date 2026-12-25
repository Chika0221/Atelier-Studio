//! 診断（ipc.md §4.2）。HID・音声・udev・uinput の状態をまとめる。
//!
//! 音声と udev の確認は OS 依存なので、本来は `atelier-platform` に置く予定
//! （docs/directory-structure.md §3.2）。今は crate を作らず、ここに cfg で閉じ込めている。

use atelier_ipc::message::{Check, Diagnostics, KeyboardState, KeyboardStatus};

/// udev ルールとして認めるファイル（どれか1つあればよい）。
/// Vial 公式のルールでも hidraw が開けるようになるので、それも認める。
#[cfg(target_os = "linux")]
const UDEV_RULE_PATHS: &[&str] = &[
    "/etc/udev/rules.d/59-atelier.rules",
    "/usr/lib/udev/rules.d/59-atelier.rules",
    "/lib/udev/rules.d/59-atelier.rules",
    "/etc/udev/rules.d/59-vial.rules",
    "/etc/udev/rules.d/99-vial.rules",
];

pub fn collect(keyboard: &KeyboardStatus) -> Diagnostics {
    Diagnostics {
        hid: hid_check(keyboard),
        audio: audio_check(),
        udev: udev_check(),
        uinput: Some(uinput_check()),
    }
}

pub fn hid_check(keyboard: &KeyboardStatus) -> Check {
    let msg = keyboard.message.clone().unwrap_or_default();
    match keyboard.status {
        KeyboardState::Connected => Check::ok(),
        KeyboardState::NotFound => Check::error("not_found", msg),
        KeyboardState::PermissionDenied => Check::error("permission_denied", msg),
        KeyboardState::Unsupported => Check::error("unsupported", msg),
        KeyboardState::Error => Check::error("device_error", msg),
        KeyboardState::ClosedByVialMode => Check::error("closed_by_vial_mode", msg),
    }
}

#[cfg(target_os = "linux")]
fn udev_check() -> Check {
    if UDEV_RULE_PATHS.iter().any(|p| std::path::Path::new(p).exists()) {
        Check::ok()
    } else {
        Check::error(
            "rule_missing",
            "59-atelier.rules が見つかりません（docs/linux-setup.md）",
        )
    }
}

#[cfg(not(target_os = "linux"))]
fn udev_check() -> Check {
    Check::not_applicable()
}

/// マクロのキー送信用に `/dev/uinput` へ書けるか（開くだけで、仮想デバイスは作らない）。
#[cfg(target_os = "linux")]
fn uinput_check() -> Check {
    match std::fs::OpenOptions::new().write(true).open("/dev/uinput") {
        Ok(_) => Check::ok(),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Check::error(
            "not_found",
            "/dev/uinput がありません（uinput カーネルモジュールを読み込んでください）",
        ),
        Err(e) if e.kind() == std::io::ErrorKind::PermissionDenied => Check::error(
            "permission_denied",
            "/dev/uinput に書けません。マクロのキー送信には udev ルールが必要です（docs/linux-setup.md）",
        ),
        Err(e) => Check::error("permission_denied", format!("/dev/uinput を開けません: {e}")),
    }
}

#[cfg(not(target_os = "linux"))]
fn uinput_check() -> Check {
    Check::not_applicable()
}

#[cfg(target_os = "linux")]
fn audio_check() -> Check {
    use std::process::{Command, Stdio};
    match Command::new("pactl")
        .arg("info")
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
    {
        Ok(s) if s.success() => Check::ok(),
        Ok(_) => Check::error(
            "pulse_unavailable",
            "pactl info が失敗しました（pipewire-pulse 等が動いていません）",
        ),
        Err(_) => Check::error("pactl_not_found", "pactl が見つかりません"),
    }
}

#[cfg(windows)]
fn audio_check() -> Check {
    match crate::platform::windows_audio::check_default_output() {
        Ok(()) => Check::ok(),
        Err(message) => Check::error("core_audio_failed", message),
    }
}

#[cfg(not(any(target_os = "linux", windows)))]
fn audio_check() -> Check {
    Check::not_applicable()
}
