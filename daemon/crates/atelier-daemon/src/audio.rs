//! アプリ別音量（ipc.md §4.32〜§4.34・§5.11）。
//!
//! `pactl` は外部コマンドで時間がかかることがあるので、HID を扱う状態機械とは別の
//! 「音声用のスレッド」で順に処理する（Dart の Isolate にメッセージを送るのに近い）。
//! 1本のスレッドに並べるので、書き込みと一覧の順序が入れ替わらない。
//!
//! 将来のキーボードのフェーダーも [`AudioService::submit`] に [`Command::SetVolume`] を渡す。

use std::collections::BTreeMap;
use std::sync::mpsc::{self, Receiver, RecvTimeoutError, Sender};
use std::thread;
use std::time::{Duration, Instant};

use atelier_ipc::message::{
    AudioApp, AudioSetMuteParams, AudioSetVolumeParams, AudioState, ErrorBody, ErrorCode, Event,
};
use atelier_ipc::server::Broadcaster;
use serde_json::Value;

use crate::platform::audio::{AudioBackend, AudioStream};

/// 続けて起きた変化をまとめる時間。
const DEBOUNCE: Duration = Duration::from_millis(150);

/// 結果を返す関数。`FnOnce` なので1回だけ呼べる。音声用のスレッドに渡すので `Send`。
pub type Reply = Box<dyn FnOnce(Result<Value, ErrorBody>) + Send>;

/// 音声用のスレッドに頼むこと。
pub enum Command {
    List,
    SetVolume(AudioSetVolumeParams),
    SetMute(AudioSetMuteParams),
}

enum Job {
    Request(Command, Reply),
    /// 監視からの「何か変わった」。
    Changed,
}

/// 音声用のスレッドへの送り口。
pub struct AudioService {
    tx: Sender<Job>,
}

impl AudioService {
    /// 音声用のスレッドを起動する。`backend` はそのスレッドに move する（以後こちらからは触れない）。
    pub fn start(mut backend: Box<dyn AudioBackend>, broadcaster: Broadcaster) -> std::io::Result<Self> {
        let (tx, rx) = mpsc::channel();
        let changed = tx.clone();
        thread::Builder::new().name("audio".into()).spawn(move || {
            let guard = backend.watch(Box::new(move || {
                let _ = changed.send(Job::Changed);
            }));
            run(backend.as_mut(), &rx, &broadcaster);
            drop(guard);
        })?;
        Ok(Self { tx })
    }

    /// 頼んで、すぐ戻る。終わったら `reply` が呼ばれる。
    pub fn submit(&self, command: Command, reply: Reply) {
        if let Err(mpsc::SendError(Job::Request(_, reply))) = self.tx.send(Job::Request(command, reply)) {
            reply(Err(ErrorBody::new(ErrorCode::Internal, "音量は使えません")));
        }
    }
}

/// 監視も `tx` を持つのでチャネルは閉じない。デーモンが終わるまで回る。
fn run(backend: &mut dyn AudioBackend, rx: &Receiver<Job>, broadcaster: &Broadcaster) {
    // 変化を知らせる予定の時刻。続けて変化が来ても延ばさない（スライダー操作中も定期的に届くように）
    let mut flush_at: Option<Instant> = None;
    loop {
        let job = match flush_at {
            Some(at) => rx.recv_timeout(at.saturating_duration_since(Instant::now())),
            None => rx.recv().map_err(|_| RecvTimeoutError::Disconnected),
        };
        match job {
            Ok(Job::Request(command, reply)) => reply(handle(backend, command)),
            Ok(Job::Changed) => {
                flush_at.get_or_insert_with(|| Instant::now() + DEBOUNCE);
            }
            Err(RecvTimeoutError::Timeout) => {}
            Err(RecvTimeoutError::Disconnected) => break,
        }
        if flush_at.is_some_and(|at| Instant::now() >= at) {
            flush_at = None;
            let state = match backend.streams() {
                Ok(streams) => AudioState {
                    apps: group(&streams),
                    error: None,
                },
                Err(e) => AudioState {
                    apps: Vec::new(),
                    error: Some(e),
                },
            };
            broadcaster.send(&Event::AudioChanged(state));
        }
    }
}

fn to_value<T: serde::Serialize>(v: &T) -> Result<Value, ErrorBody> {
    serde_json::to_value(v).map_err(|e| ErrorBody::new(ErrorCode::Internal, e.to_string()))
}

fn handle(backend: &mut dyn AudioBackend, command: Command) -> Result<Value, ErrorBody> {
    // 書き込みの前にも読み直す（再生の番号は入れ替わるので、覚えておかない）
    let streams = backend.streams()?;
    match command {
        Command::List => to_value(&AudioState {
            apps: group(&streams),
            error: None,
        }),
        Command::SetVolume(p) => {
            let (mut app, indices) = find(&streams, &p.id)?;
            for i in indices {
                backend.set_volume(i, p.volume)?;
            }
            app.volume = p.volume;
            to_value(&app)
        }
        Command::SetMute(p) => {
            let (mut app, indices) = find(&streams, &p.id)?;
            for i in indices {
                backend.set_mute(i, p.muted)?;
            }
            app.muted = p.muted;
            to_value(&app)
        }
    }
}

/// アプリと、そのアプリの再生の番号。
fn find(streams: &[AudioStream], id: &str) -> Result<(AudioApp, Vec<u32>), ErrorBody> {
    let app = group(streams)
        .into_iter()
        .find(|a| a.id == id)
        .ok_or_else(|| ErrorBody::new(ErrorCode::NotFound, format!("再生中のアプリ {id} がありません")))?;
    let indices = streams
        .iter()
        .filter(|s| app_id(s) == id)
        .map(|s| s.index)
        .collect();
    Ok((app, indices))
}

/// OS に依存しない論理名（ipc.md「AudioApp」）。
fn app_id(s: &AudioStream) -> String {
    let logical = |raw: &str| {
        let lower = raw.trim().to_lowercase();
        let name = lower.strip_suffix(".exe").unwrap_or(&lower);
        (!name.is_empty()).then(|| name.to_owned())
    };
    s.binary
        .as_deref()
        .and_then(logical)
        .or_else(|| s.app_name.as_deref().and_then(logical))
        .unwrap_or_else(|| format!("#{}", s.index))
}

/// 再生をアプリごとにまとめる。代表値の決め方は ipc.md「AudioApp」。
pub fn group(streams: &[AudioStream]) -> Vec<AudioApp> {
    let mut sorted: Vec<&AudioStream> = streams.iter().collect();
    sorted.sort_by_key(|s| s.index);
    // `BTreeMap` はキー（id）の順に並ぶ Map
    let mut apps: BTreeMap<String, AudioApp> = BTreeMap::new();
    for s in sorted {
        let id = app_id(s);
        let app = apps.entry(id.clone()).or_insert_with(|| AudioApp {
            id,
            name: s
                .app_name
                .as_ref()
                .or(s.binary.as_ref())
                .or(s.media_name.as_ref())
                .cloned()
                .unwrap_or_else(|| "不明なアプリ".into()),
            volume: 0,
            muted: true,
            streams: 0,
        });
        app.volume = s.volumes.iter().copied().fold(app.volume, u32::max);
        app.muted &= s.muted;
        app.streams += 1;
    }
    apps.into_values().collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn stream(
        index: u32,
        binary: Option<&str>,
        name: Option<&str>,
        volumes: &[u32],
        muted: bool,
    ) -> AudioStream {
        AudioStream {
            index,
            binary: binary.map(str::to_owned),
            app_name: name.map(str::to_owned),
            media_name: None,
            volumes: volumes.to_vec(),
            muted,
        }
    }

    #[test]
    fn groups_streams_of_the_same_app() {
        let apps = group(&[
            stream(9, Some("firefox"), Some("Firefox (2)"), &[30, 120], false),
            stream(3, Some("Firefox.exe"), Some("Firefox"), &[80, 40], true),
            stream(4, None, Some("Music Player"), &[50], true),
            stream(5, None, Some("music player"), &[10], true),
            stream(7, None, None, &[], false),
        ]);
        let got: Vec<_> = apps
            .iter()
            .map(|a| (a.id.as_str(), a.name.as_str(), a.volume, a.muted, a.streams))
            .collect();
        assert_eq!(
            got,
            [
                ("#7", "不明なアプリ", 0, false, 1),
                // 最大の値。1つでも鳴っていればミュートではない。名前は番号の小さい方
                ("firefox", "Firefox", 120, false, 2),
                ("music player", "Music Player", 50, true, 2),
            ]
        );
    }
}
