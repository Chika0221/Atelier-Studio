//! GUI との IPC（127.0.0.1 の TCP + JSON Lines + トークン）。
//!
//! 契約の正は `protocol/ipc.md`。fixtures（`protocol/fixtures/*.jsonl`）を Rust と Dart の
//! 両方のテストが読んで、往復変換できることを確かめる。

pub mod agent;
pub mod audio;
pub mod auth;
pub mod bundle;
pub mod history;
pub mod macro_approval;
pub mod macros;
pub mod message;
pub mod server;
pub mod trial;

/// このデーモンが話す IPC プロトコルのバージョン（ipc.md 冒頭）。
pub const PROTOCOL_VERSION: u32 = 1;
