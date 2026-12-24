//! アプリ別音量の要求（ipc.md §4.32〜§4.34）。`App` の一部。
//!
//! ここでは呼び出し元と値を確かめるだけで、`pactl` は音声用のスレッド（`crate::audio`）で動かす。

use atelier_ipc::message::{Caller, ClientKind, ErrorBody, ErrorCode, Request};

use super::App;
use crate::audio::{Command, Reply};

/// 音量の上限（%）。
const MAX_VOLUME: u32 = 100;

impl App {
    /// `audio.*` を受ける。応答は `reply` で返る（このスレッドは `pactl` を待たない）。
    pub(super) fn dispatch_audio(&mut self, request: Request, caller: Caller, reply: Reply) {
        // 書き込みは GUI だけ（CLI は対話的でも通さない）
        if caller.kind != ClientKind::Gui && !matches!(request, Request::AudioList) {
            return reply(Err(ErrorBody::new(
                ErrorCode::PermissionDenied,
                "音量の変更は設定 GUI からだけ行えます",
            )));
        }
        let command = match request {
            Request::AudioList => Command::List,
            Request::AudioSetVolume(p) if p.volume > MAX_VOLUME => {
                return reply(Err(ErrorBody::new(
                    ErrorCode::InvalidParams,
                    format!("volume は 0〜{MAX_VOLUME} です: {}", p.volume),
                )));
            }
            Request::AudioSetVolume(p) => Command::SetVolume(p),
            Request::AudioSetMute(p) => Command::SetMute(p),
            _ => unreachable!("dispatch が audio.* だけを渡す"),
        };
        match &self.audio {
            Some(audio) => audio.submit(command, reply),
            None => reply(Err(ErrorBody::new(ErrorCode::Internal, "音量は使えません"))),
        }
    }
}
