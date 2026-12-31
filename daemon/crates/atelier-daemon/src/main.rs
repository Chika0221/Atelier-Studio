//! Atelier 常駐デーモン。
//!
//! 起動すると:
//! 0. 設定ディレクトリのロックを取る。別のデーモンが動いていれば何もせず終わる（[`single_instance`]）
//! 1. `127.0.0.1` の空きポートで listen し、ポート・トークン・PID を `daemon.json` に書く（ipc.md §1.1）
//! 2. IPC スレッドを起動する（GUI からの接続を待つ）
//! 3. トレイのスレッドを起動する（[`tray`]）
//! 4. このスレッドで状態機械（[`app::App`]）を回す。HID を開くのはこのスレッドだけ
//!
//! キーボードの抜き挿しは、画面下のポップアップで知らせる（[`popup`]）。
//!
//! アプリ別音量の `pactl` は、状態機械を止めないように専用のスレッドで動かす（[`audio`]）。
//!
//! `ATELIER_FAKE_KEYBOARD=1` を付けると、実機の代わりに仮想キーボードを使う（[`virtual_keyboard`]）。
//!
//! ログは `RUST_LOG=debug` などで細かくできる（既定は info）。
//!
//! 設定ディレクトリは `ATELIER_CONFIG_DIR` があればそこ、無ければ
//! Linux `~/.config/atelier/`（`XDG_CONFIG_HOME` を尊重）/ Windows `%APPDATA%\atelier\`。

mod app;
mod approval;
mod audio;
mod audit;
mod diagnostics;
mod guardrail;
mod gui_launcher;
mod history;
mod keyboard;
mod keymap_service;
mod macros;
mod notify;
mod platform;
mod popup;
mod single_instance;
mod tray;
mod trial;
mod virtual_keyboard;

#[cfg(test)]
mod tests;

use std::net::TcpListener;
use std::path::PathBuf;
use std::sync::mpsc;

use atelier_hid::HidBackend;
use atelier_ipc::auth::{ConnectionFile, generate_token, write_connection_file};
use atelier_ipc::server::{ServerConfig, spawn};

fn config_dir() -> Option<PathBuf> {
    if let Some(dir) = std::env::var_os("ATELIER_CONFIG_DIR").filter(|v| !v.is_empty()) {
        return Some(PathBuf::from(dir));
    }
    dirs::config_dir().map(|d| d.join("atelier"))
}

fn main() {
    env_logger::Builder::from_env(env_logger::Env::default().default_filter_or("info")).init();

    if let Err(e) = run() {
        log::error!("{e}");
        std::process::exit(1);
    }
}

fn run() -> Result<(), String> {
    // 値がおかしいときは、接続ファイルを書く前に起動をやめる
    let use_virtual = virtual_keyboard::is_enabled(std::env::var_os(virtual_keyboard::ENV_VAR).as_deref())?;
    let dir = config_dir().ok_or("設定ディレクトリが分かりません")?;
    // listen・接続ファイル・HID より前にロックを取る。`_lock` はこの関数の終わり（＝終了）まで持つ
    let Some(_lock) =
        single_instance::acquire(&dir).map_err(|e| format!("ロックファイルを使えません: {e}"))?
    else {
        // 正常終了にする（systemd の Restart=on-failure で起動を繰り返さないように）
        log::info!("デーモンはすでに動いているので終了します（{}）", dir.display());
        return Ok(());
    };
    let listener = TcpListener::bind("127.0.0.1:0").map_err(|e| format!("listen できません: {e}"))?;
    let port = listener.local_addr().map_err(|e| e.to_string())?.port();
    let token = generate_token().map_err(|e| format!("トークンを作れません: {e}"))?;

    let (tx, rx) = mpsc::channel();
    let broadcaster = spawn(
        listener,
        ServerConfig {
            token: token.clone(),
            protocol_version: atelier_ipc::PROTOCOL_VERSION,
            daemon_version: env!("CARGO_PKG_VERSION").into(),
        },
        // IPC とトレイが同じチャネルに入れるので、送り口を複製して両方に持たせる
        tx.clone(),
    );

    let file = ConnectionFile {
        protocol_version: atelier_ipc::PROTOCOL_VERSION,
        port,
        token,
        pid: std::process::id(),
    };
    let path = write_connection_file(&dir, &file).map_err(|e| format!("接続ファイルを書けません: {e}"))?;
    log::info!(
        "IPC: 127.0.0.1:{port} で待ち受けます（接続ファイル: {}）",
        path.display()
    );

    // 実機用と仮想は別の型なので、`Box<dyn HidBackend>`（trait オブジェクト）にそろえて実行時に選ぶ
    let backend: Box<dyn HidBackend> = if use_virtual {
        virtual_keyboard::backend()
    } else {
        Box::new(
            atelier_hid::transport::HidapiBackend::new()
                .map_err(|e| format!("HID を初期化できません: {e}"))?,
        )
    };
    // マクロ（ipc.md §4.8〜）。ファイルは設定ディレクトリの macros/・actions/・approvals.json
    let macros = macros::MacroService::new(dir.clone(), platform::default_adapter(), broadcaster.clone());
    // 適用済みの履歴（ipc.md §4.17〜）。ファイルは設定ディレクトリの history.json
    let history = history::HistoryService::load(dir.clone());
    // アプリ別音量（ipc.md §4.32〜）。専用のスレッドを起動する
    let audio = audio::AudioService::start(
        platform::audio::default_backend(&broadcaster),
        broadcaster.clone(),
    )
    .map_err(|e| format!("音声用のスレッドを起動できません: {e}"))?;
    // 監査ログ（ipc.md §4.27）。ファイルは設定ディレクトリの audit.jsonl
    let mut app = app::App::new(backend, broadcaster)
        .with_macros(macros)
        .with_history(history)
        // 試し打ちの記録。残っていれば、キーボードが繋がった時点で元に戻す
        .with_trial(trial::TrialService::load(dir.clone()))
        .with_audio(audio)
        .with_audit(audit::AuditLog::new(dir.clone()))
        .with_notifier(notify::default_notifier())
        .with_launcher(Box::new(gui_launcher::ProcessLauncher::beside_current_exe()))
        .with_popup(popup::default_popup());
    if let Some(sink) = tray::spawn(tx) {
        app = app.with_tray(sink);
    }
    app.run(rx);
    Ok(())
}
