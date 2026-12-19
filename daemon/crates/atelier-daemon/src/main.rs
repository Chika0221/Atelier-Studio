//! Atelier 常駐デーモン。
//!
//! 起動すると:
//! 1. `127.0.0.1` の空きポートで listen し、ポート・トークン・PID を `daemon.json` に書く（ipc.md §1.1）
//! 2. IPC スレッドを起動する（GUI からの接続を待つ）
//! 3. このスレッドで状態機械（[`app::App`]）を回す。HID を開くのはこのスレッドだけ
//!
//! ログは `RUST_LOG=debug` などで細かくできる（既定は info）。
//!
//! 設定ディレクトリは `ATELIER_CONFIG_DIR` があればそこ、無ければ
//! Linux `~/.config/atelier/`（`XDG_CONFIG_HOME` を尊重）/ Windows `%APPDATA%\atelier\`。

mod app;
mod approval;
mod audit;
mod diagnostics;
mod guardrail;
mod history;
mod keyboard;
mod keymap_service;
mod macros;
mod notify;
mod platform;

#[cfg(test)]
mod tests;

use std::net::TcpListener;
use std::path::PathBuf;
use std::sync::mpsc;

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
    let dir = config_dir().ok_or("設定ディレクトリが分かりません")?;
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
        tx,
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

    let backend =
        atelier_hid::transport::HidapiBackend::new().map_err(|e| format!("HID を初期化できません: {e}"))?;
    // マクロ（ipc.md §4.8〜）。ファイルは設定ディレクトリの macros/・actions/・approvals.json
    let macros = macros::MacroService::new(dir.clone(), platform::default_adapter(), broadcaster.clone());
    // 適用済みの履歴（ipc.md §4.17〜）。ファイルは設定ディレクトリの history.json
    let history = history::HistoryService::load(dir.clone());
    // 監査ログ（ipc.md §4.27）。ファイルは設定ディレクトリの audit.jsonl
    app::App::new(Box::new(backend), broadcaster)
        .with_macros(macros)
        .with_history(history)
        .with_audit(audit::AuditLog::new(dir.clone()))
        .with_notifier(notify::default_notifier())
        .run(rx);
    Ok(())
}
