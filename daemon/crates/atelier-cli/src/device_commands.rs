//! デーモンと PC 側の状態を扱うコマンド（`diag`・`vial-mode`・`audio sessions`）。

use atelier_ipc::message::{AudioState, Check, CheckStatus, Diagnostics, Request, VialMode};
use serde_json::{Value, json};

use crate::commands::{CmdResult, Ctx, call};

const CLI_VERSION: &str = env!("CARGO_PKG_VERSION");

/// 診断の失敗コード（ipc.md §4.2）ごとの対処。
fn remedy(item: &str, code: &str) -> &'static str {
    match (item, code) {
        ("hid", "not_found") => "キーボードを接続してください",
        ("hid", "permission_denied") => {
            "udev ルールを入れて、キーボードを挿し直してください（docs/linux-setup.md）"
        }
        ("hid", "unsupported") => "Vial 対応のファームウェアか確かめてください",
        ("hid", "device_error") => "キーボードを挿し直してください",
        ("hid", "closed_by_vial_mode") => "Vial を閉じてから `atelier vial-mode off` を実行してください",
        ("udev", _) => "59-atelier.rules を入れてください（docs/linux-setup.md）",
        ("uinput", "not_found") => "`sudo modprobe uinput` でモジュールを読み込んでください",
        ("uinput", _) => "udev ルールを入れて、ログインし直してください（docs/linux-setup.md）",
        ("audio", "pactl_not_found") => "pactl（libpulse / pulseaudio-utils）を入れてください",
        ("audio", "core_audio_failed") => "Windows のサウンド設定で、出力デバイスが有効か確かめてください",
        ("audio", _) => "PipeWire（pipewire-pulse）か PulseAudio を起動してください",
        _ => "`atelier log` で状況を確かめてください",
    }
}

pub fn diag(ctx: &mut Ctx) -> CmdResult {
    let mut c = ctx.connect()?;
    let daemon_version = c.daemon_version.clone();
    let d: Diagnostics = call(&mut c, Request::DiagnosticsGet)?;
    let mut human = format!("atelier: {CLI_VERSION} / デーモン: {daemon_version}\n");
    if daemon_version != CLI_VERSION {
        human.push_str("バージョンが違います。両方を同じバージョンにして、デーモンを起動し直してください\n");
    }
    let items: [(&str, &str, Option<&Check>); 4] = [
        ("hid", "キーボード (HID)", Some(&d.hid)),
        ("udev", "udev ルール", Some(&d.udev)),
        ("uinput", "キー送信 (uinput)", d.uinput.as_ref()),
        ("audio", "音声", Some(&d.audio)),
    ];
    let mut checks = serde_json::Map::new();
    for (id, title, check) in items {
        let Some(check) = check else { continue };
        let mut value = serde_json::to_value(check).unwrap_or(Value::Null);
        match check.status {
            CheckStatus::Ok => human.push_str(&format!("OK    {title}\n")),
            CheckStatus::NotApplicable => human.push_str(&format!("-     {title}（この OS では不要）\n")),
            CheckStatus::Error => {
                let code = check.code.as_deref().unwrap_or("");
                let hint = remedy(id, code);
                human.push_str(&format!(
                    "NG    {title}: {} [{code}]\n      対処: {hint}\n",
                    check.message.as_deref().unwrap_or("")
                ));
                value["hint"] = json!(hint);
            }
        }
        checks.insert(id.to_owned(), value);
    }
    ctx.emit(
        "diag",
        json!({"cli_version": CLI_VERSION, "daemon_version": daemon_version, "checks": checks}),
        &human,
    );
    Ok(())
}

pub fn vial_mode(ctx: &mut Ctx, active: bool) -> CmdResult {
    let mut c = ctx.connect()?;
    let r: VialMode = call(&mut c, Request::VialModeSet(VialMode { active })).map_err(|mut e| {
        if e.code == "PERMISSION_DENIED" {
            e.hint = "デーモンが古いので CLI から切り替えられません。デーモンを更新するか、GUI かトレイで切り替えてください".into();
        }
        e
    })?;
    ctx.emit(
        "vial-mode",
        json!({"vial_mode": r.active}),
        if r.active {
            "Vialモード: オン（キーボードを手放しました。終わったら `atelier vial-mode off`）"
        } else {
            "Vialモード: オフ"
        },
    );
    Ok(())
}

pub fn audio_sessions(ctx: &mut Ctx) -> CmdResult {
    let mut c = ctx.connect()?;
    let r: AudioState = call(&mut c, Request::AudioList).map_err(|mut e| {
        if e.code == "ERROR" {
            e.hint = "`atelier diag` で音声の状態を確かめてください".into();
        }
        e
    })?;
    let mut human = String::new();
    for a in &r.apps {
        human.push_str(&format!(
            "{:<20} {:>3}%{}  {}（{} 本）\n",
            a.id,
            a.volume,
            if a.muted { " ミュート" } else { "" },
            a.name,
            a.streams
        ));
    }
    if r.apps.is_empty() {
        human.push_str("再生中のアプリはありません\n");
    }
    ctx.emit("audio sessions", json!({"apps": r.apps}), &human);
    Ok(())
}
