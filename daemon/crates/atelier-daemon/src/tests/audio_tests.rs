//! アプリ別音量（ipc.md §4.32〜§4.34・§5.11）。偽の音声で確かめるので、この PC の音量は変わらない。

use std::sync::mpsc::Receiver;
use std::time::{Duration, Instant};

use atelier_ipc::message::*;
use atelier_ipc::server::{Broadcaster, Connection, Incoming};
use serde_json::{Value, json};

use super::app_with_broadcaster;
use crate::app::App;
use crate::audio::AudioService;
use crate::platform::audio::AudioStream;
use crate::platform::fake::FakeAudio;

const WAIT: Duration = Duration::from_secs(5);

fn stream(index: u32, binary: &str, volume: u32) -> AudioStream {
    AudioStream {
        index,
        binary: Some(binary.into()),
        app_name: None,
        media_name: None,
        volumes: vec![volume, volume],
        muted: false,
    }
}

fn setup() -> (App, FakeAudio, Receiver<String>) {
    let audio = FakeAudio::default();
    audio.0.lock().unwrap().streams = vec![
        stream(1, "firefox", 80),
        stream(2, "spotify", 150),
        stream(3, "firefox", 30),
    ];
    let broadcaster = Broadcaster::default();
    let events = broadcaster.subscribe();
    let (app, _) = app_with_broadcaster(vec![], broadcaster.clone());
    let service = AudioService::start(Box::new(audio.clone()), broadcaster).unwrap();
    (app.with_audio(service), audio, events)
}

/// 要求を送って、応答を待つ。
fn call(app: &mut App, request: Request, caller: Caller) -> Result<Value, ErrorBody> {
    let (conn, rx) = Connection::pair();
    app.dispatch(Incoming {
        conn,
        id: 1,
        request,
        caller,
    });
    Response::decode(&rx.recv_timeout(WAIT).unwrap()).unwrap().outcome
}

fn set_volume(id: &str, volume: u32) -> Request {
    Request::AudioSetVolume(AudioSetVolumeParams {
        id: id.into(),
        volume,
    })
}

fn set_mute(id: &str, muted: bool) -> Request {
    Request::AudioSetMute(AudioSetMuteParams { id: id.into(), muted })
}

#[test]
fn list_groups_apps_and_writes_reach_every_stream() {
    let (mut app, audio, _events) = setup();
    let r = call(&mut app, Request::AudioList, Caller::gui()).unwrap();
    assert_eq!(
        r,
        json!({"apps": [
            {"id": "firefox", "name": "firefox", "volume": 80, "muted": false, "streams": 2},
            // 100% を超える値はそのまま
            {"id": "spotify", "name": "spotify", "volume": 150, "muted": false, "streams": 1},
        ]})
    );
    assert!(audio.0.lock().unwrap().writes.is_empty());

    let r = call(&mut app, set_volume("firefox", 40), Caller::gui()).unwrap();
    assert_eq!((&r["volume"], &r["streams"]), (&json!(40), &json!(2)));
    let r = call(&mut app, set_mute("firefox", true), Caller::gui()).unwrap();
    assert_eq!(r["muted"], json!(true));
    let writes: Vec<(u32, String)> = audio.0.lock().unwrap().writes.clone();
    let expect = [
        (1, "volume 40"),
        (3, "volume 40"),
        (1, "mute true"),
        (3, "mute true"),
    ];
    assert_eq!(writes, expect.map(|(i, s)| (i, s.to_owned())));
}

#[test]
fn rejects_out_of_range_and_unknown_app() {
    let (mut app, audio, _events) = setup();
    let e = call(&mut app, set_volume("firefox", 101), Caller::gui()).unwrap_err();
    assert_eq!(e.code, ErrorCode::InvalidParams);
    let e = call(&mut app, set_volume("nothing", 10), Caller::gui()).unwrap_err();
    assert_eq!(e.code, ErrorCode::NotFound);
    assert!(audio.0.lock().unwrap().writes.is_empty());
}

#[test]
fn cli_and_agent_can_list_but_not_write() {
    let (mut app, audio, _events) = setup();
    let interactive = Caller {
        kind: ClientKind::Cli,
        interactive: true,
        agent_session: false,
    };
    let agent = Caller {
        interactive: false,
        ..interactive
    };
    for caller in [interactive, agent] {
        assert!(call(&mut app, Request::AudioList, caller).is_ok());
        for request in [set_volume("firefox", 10), set_mute("firefox", true)] {
            let e = call(&mut app, request, caller).unwrap_err();
            assert_eq!(e.code, ErrorCode::PermissionDenied);
        }
    }
    assert!(audio.0.lock().unwrap().writes.is_empty());
}

fn next_audio_event(events: &Receiver<String>) -> AudioState {
    loop {
        match Event::decode(&events.recv_timeout(WAIT).unwrap()).unwrap() {
            Event::AudioChanged(s) => return s,
            _ => continue,
        }
    }
}

#[test]
fn changes_are_coalesced_into_one_event_and_errors_are_reported() {
    let (mut app, audio, events) = setup();
    // 監視の登録を待つ（一覧に答えた後なら登録済み）
    call(&mut app, Request::AudioList, Caller::gui()).unwrap();
    let notify = |n: usize| {
        let st = audio.0.lock().unwrap();
        for _ in 0..n {
            (st.on_change.as_ref().unwrap())();
        }
    };
    notify(20);
    assert_eq!(next_audio_event(&events).apps.len(), 2);
    assert!(
        events.recv_timeout(Duration::from_millis(400)).is_err(),
        "まとめて1回だけ"
    );

    audio.0.lock().unwrap().error = Some(ErrorBody::new(ErrorCode::ExecutionFailed, "x"));
    notify(1);
    let state = next_audio_event(&events);
    assert!(state.apps.is_empty());
    assert_eq!(state.error.unwrap().code, ErrorCode::ExecutionFailed);
    let e = call(&mut app, Request::AudioList, Caller::gui()).unwrap_err();
    assert_eq!(e.code, ErrorCode::ExecutionFailed);
}

#[test]
fn slow_audio_does_not_block_the_state_machine() {
    let (mut app, audio, _events) = setup();
    audio.0.lock().unwrap().delay = Duration::from_millis(500);
    let (conn, rx) = Connection::pair();
    let start = Instant::now();
    app.dispatch(Incoming {
        conn,
        id: 1,
        request: Request::AudioList,
        caller: Caller::gui(),
    });
    assert!(start.elapsed() < Duration::from_millis(300));
    assert!(rx.recv_timeout(WAIT).is_ok());
}
