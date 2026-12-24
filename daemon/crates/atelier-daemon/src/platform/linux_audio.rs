//! Linux のアプリ別音量（`pactl`。PipeWire の PulseAudio 互換でも動く）。
//!
//! - 一覧は `pactl -f json list sink-inputs`、変更は `set-sink-input-volume` / `set-sink-input-mute`。
//!   シェルを通さず引数で渡し、[`super::process`] でタイムアウトを付ける
//! - 外部での変化は `pactl subscribe` を起動しっぱなしにして受ける（定期ポーリングはしない）
//! - ロケールは `C.UTF-8` に固定する（出力が翻訳・小数点の違いで読めなくならないように。
//!   `C` だと日本語のアプリ名が壊れることがある）

use std::io::{BufRead, BufReader};
use std::process::{Child, Command, Stdio};
use std::sync::mpsc::{self, RecvTimeoutError, Sender};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

use atelier_ipc::message::{ErrorBody, ErrorCode};
use serde::Deserialize;
use serde_json::Value;

use super::audio::{AudioBackend, AudioStream, OnChange, WatchGuard};
use super::{PlatformError, process};

/// `pactl` 1回の上限。
const TIMEOUT: Duration = Duration::from_secs(3);
/// subscribe が落ちたときに再試行するまでの間隔（失敗が続くと倍にしていく）。
const RETRY_MIN: Duration = Duration::from_secs(1);
const RETRY_MAX: Duration = Duration::from_secs(30);
/// PulseAudio の音量の 100%（`PA_VOLUME_NORM`）。
const VOLUME_NORM: u64 = 65536;

fn pactl(program: &str) -> Command {
    let mut cmd = Command::new(program);
    cmd.env("LC_ALL", "C.UTF-8").env_remove("LANGUAGE");
    cmd
}

pub struct PactlAudio;

impl PactlAudio {
    fn run(&self, args: &[&str]) -> Result<Vec<u8>, ErrorBody> {
        let mut cmd = pactl("pactl");
        cmd.args(args);
        let out = process::run(cmd, "pactl", None, true, TIMEOUT).map_err(|e| {
            let code = match &e {
                PlatformError::NotFound(_) => ErrorCode::Unsupported,
                PlatformError::Timeout(_) => ErrorCode::Timeout,
                _ => ErrorCode::ExecutionFailed,
            };
            ErrorBody::new(code, e.to_string())
        })?;
        if out.code != Some(0) {
            return Err(ErrorBody::new(
                ErrorCode::ExecutionFailed,
                "pactl が失敗しました。音声サーバー（pipewire-pulse など）が動いているか確認してください",
            ));
        }
        Ok(out.stdout)
    }
}

#[derive(Deserialize)]
struct SinkInputWire {
    index: u32,
    #[serde(default)]
    mute: bool,
    #[serde(default)]
    volume: std::collections::BTreeMap<String, ChannelWire>,
    #[serde(default)]
    properties: std::collections::BTreeMap<String, Value>,
}

#[derive(Deserialize)]
struct ChannelWire {
    value: u64,
}

/// `pactl -f json list sink-inputs` の出力を読む。知らないキーは無視する。
pub fn parse_sink_inputs(json: &[u8]) -> Result<Vec<AudioStream>, ErrorBody> {
    let list: Vec<SinkInputWire> = serde_json::from_slice(json).map_err(|e| {
        ErrorBody::new(
            ErrorCode::ExecutionFailed,
            format!("pactl の出力を読めません: {e}"),
        )
    })?;
    Ok(list
        .into_iter()
        .map(|w| {
            // 空文字は「無い」と同じ扱い
            let prop = |key: &str| {
                w.properties
                    .get(key)
                    .and_then(Value::as_str)
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                    .map(str::to_owned)
            };
            AudioStream {
                index: w.index,
                binary: prop("application.process.binary"),
                app_name: prop("application.name"),
                media_name: prop("media.name"),
                // 四捨五入して % にする
                volumes: w
                    .volume
                    .values()
                    .map(|c| ((c.value.saturating_mul(100) + VOLUME_NORM / 2) / VOLUME_NORM) as u32)
                    .collect(),
                muted: w.mute,
            }
        })
        .collect())
}

/// `pactl subscribe` の1行が、再生の一覧に関わる変化か。
fn is_sink_input_event(line: &str) -> bool {
    line.contains(" on sink-input ")
}

impl AudioBackend for PactlAudio {
    fn streams(&mut self) -> Result<Vec<AudioStream>, ErrorBody> {
        parse_sink_inputs(&self.run(&["-f", "json", "list", "sink-inputs"])?)
    }

    fn set_volume(&mut self, index: u32, percent: u32) -> Result<(), ErrorBody> {
        self.run(&[
            "set-sink-input-volume",
            &index.to_string(),
            &format!("{percent}%"),
        ])
        .map(drop)
    }

    fn set_mute(&mut self, index: u32, muted: bool) -> Result<(), ErrorBody> {
        let flag = if muted { "1" } else { "0" };
        self.run(&["set-sink-input-mute", &index.to_string(), flag])
            .map(drop)
    }

    fn watch(&mut self, on_change: OnChange) -> Option<WatchGuard> {
        match Watcher::start(subscribe_command, on_change) {
            Ok(w) => Some(Box::new(w)),
            Err(e) => {
                log::warn!("音量の監視を始められません: {e}");
                None
            }
        }
    }
}

/// `pactl subscribe` を起動する。
///
/// デーモンが強制終了されても子が残らないように、`setpriv --pdeathsig`（util-linux）を挟んで
/// 「親が死んだら子にも SIGTERM」を付ける（libc などの依存を足さないため）。無ければ直接起動する。
fn subscribe_command() -> std::io::Result<Child> {
    let spawn = |mut cmd: Command| {
        cmd.arg("subscribe")
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()
    };
    let mut with_pdeathsig = pactl("setpriv");
    with_pdeathsig.args(["--pdeathsig", "TERM", "--", "pactl"]);
    match spawn(with_pdeathsig) {
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => spawn(pactl("pactl")),
        other => other,
    }
}

/// 監視スレッドの持ち手。drop すると子プロセスを止めて、スレッドが終わるのを待つ。
struct Watcher {
    /// 持ち手（こちら）と監視スレッドの両方から触るので `Arc<Mutex<…>>` で共有する。
    child: Arc<Mutex<Option<Child>>>,
    /// この送り口が drop されると、監視スレッドは止める合図だと分かる。
    stop: Option<Sender<()>>,
    thread: Option<thread::JoinHandle<()>>,
}

impl Watcher {
    fn start(
        spawn: impl Fn() -> std::io::Result<Child> + Send + 'static,
        on_change: OnChange,
    ) -> std::io::Result<Self> {
        let child: Arc<Mutex<Option<Child>>> = Arc::default();
        let (stop, stopped) = mpsc::channel::<()>();
        let shared = child.clone();
        // `move` でクロージャに所有権を渡す（スレッドはこの関数より長生きするので、借りられない）
        let thread = thread::Builder::new().name("audio-watch".into()).spawn(move || {
            let mut retry = RETRY_MIN;
            loop {
                let started = Instant::now();
                let stdout = match spawn() {
                    Ok(mut c) => {
                        let stdout = c.stdout.take();
                        // 鍵を持ったまま停止の合図を確かめる（drop とすれ違って子が残らないように）
                        let mut slot = shared.lock().unwrap();
                        *slot = Some(c);
                        if stopped.try_recv() == Err(mpsc::TryRecvError::Disconnected) {
                            kill(slot.take());
                            return;
                        }
                        stdout
                    }
                    Err(e) => {
                        log::debug!("pactl subscribe を起動できません: {e}");
                        None
                    }
                };
                if let Some(stdout) = stdout {
                    // 起動できた（落ちていた間の変化もあるので、読み直してもらう）
                    on_change();
                    for line in BufReader::new(stdout).lines().map_while(Result::ok) {
                        if is_sink_input_event(&line) {
                            on_change();
                        }
                    }
                }
                // ここに来るのは、子が終わった（音声サーバーが落ちた・drop で kill された）とき
                kill(shared.lock().unwrap().take());
                if started.elapsed() > RETRY_MAX {
                    retry = RETRY_MIN;
                }
                match stopped.recv_timeout(retry) {
                    Err(RecvTimeoutError::Timeout) => {}
                    _ => return,
                }
                // 繋がらなくなった理由を GUI に出すため、待った後にも読み直してもらう
                on_change();
                retry = (retry * 2).min(RETRY_MAX);
            }
        })?;
        Ok(Self {
            child,
            stop: Some(stop),
            thread: Some(thread),
        })
    }
}

/// 子を止めて回収する（ゾンビを残さない）。
fn kill(child: Option<Child>) {
    if let Some(mut c) = child {
        let _ = c.kill();
        let _ = c.wait();
    }
}

impl Drop for Watcher {
    fn drop(&mut self) {
        self.stop.take();
        kill(self.child.lock().unwrap().take());
        if let Some(t) = self.thread.take() {
            let _ = t.join();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// 実際の `pactl`（PipeWire）の出力を短くしたもの。
    const SAMPLE: &str = r#"[
      {"index":265,"driver":"PipeWire","corked":false,"mute":false,
       "volume":{"front-left":{"value":32768,"value_percent":"50%","db":"-18.06 dB"},
                 "front-right":{"value":98304,"value_percent":"150%","db":"10.57 dB"}},
       "balance":0.00,
       "properties":{"application.name":"Firefox","application.process.binary":"firefox",
                     "media.name":"音楽","application.process.id":"34146"}},
      {"index":266,"mute":true,"volume":{"mono":{"value":65536}},
       "properties":{"application.name":"","media.name":"/dev/zero"}},
      {"index":267,"volume":{}}
    ]"#;

    #[test]
    fn parses_sink_inputs() {
        let s = parse_sink_inputs(SAMPLE.as_bytes()).unwrap();
        assert_eq!(s.len(), 3);
        assert_eq!(s[0].binary.as_deref(), Some("firefox"));
        assert_eq!(s[0].media_name.as_deref(), Some("音楽"));
        assert_eq!(s[0].volumes, [50, 150]);
        // 名前が無い・空
        assert_eq!((s[1].binary.as_deref(), s[1].app_name.as_deref()), (None, None));
        assert_eq!((s[1].volumes.as_slice(), s[1].muted), ([100].as_slice(), true));
        assert_eq!(s[2].volumes, Vec::<u32>::new());
        assert_eq!(parse_sink_inputs(b"[]").unwrap(), []);
    }

    #[test]
    fn broken_json_is_an_error() {
        for bad in ["", "[{\"index\":", "{}", "Connection failure"] {
            let e = parse_sink_inputs(bad.as_bytes()).unwrap_err();
            assert_eq!(e.code, ErrorCode::ExecutionFailed, "{bad}");
        }
    }

    #[test]
    fn only_sink_input_events_matter() {
        assert!(is_sink_input_event("Event 'change' on sink-input #265"));
        assert!(is_sink_input_event("Event 'remove' on sink-input #265"));
        assert!(!is_sink_input_event("Event 'change' on sink #57"));
        assert!(!is_sink_input_event("Event 'new' on client #193"));
    }

    /// `pactl` の代わりの `sh` で、通知・停止時に子が残らないことを確かめる。
    #[test]
    fn watcher_reports_events_and_kills_the_child_on_drop() {
        let (tx, rx) = mpsc::channel();
        let pid = Arc::new(Mutex::new(0));
        let seen = pid.clone();
        let watcher = Watcher::start(
            move || {
                let child = Command::new("sh")
                    .args(["-c", "echo \"Event 'new' on sink-input #1\"; exec sleep 30"])
                    .stdout(Stdio::piped())
                    .spawn()?;
                *seen.lock().unwrap() = child.id();
                Ok(child)
            },
            Box::new(move || {
                let _ = tx.send(());
            }),
        )
        .unwrap();
        // 起動した分と、イベントの分
        for _ in 0..2 {
            rx.recv_timeout(Duration::from_secs(5)).unwrap();
        }
        let proc = format!("/proc/{}", pid.lock().unwrap());
        assert!(std::path::Path::new(&proc).exists());
        let start = Instant::now();
        drop(watcher);
        assert!(start.elapsed() < Duration::from_secs(5));
        assert!(!std::path::Path::new(&proc).exists(), "子プロセスが残っています");
    }
}
