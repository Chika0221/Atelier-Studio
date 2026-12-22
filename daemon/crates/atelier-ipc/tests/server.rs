//! 実際に TCP で繋いで、認証と振り分けを確かめる。

use std::io::{BufRead, BufReader, Write};
use std::net::{TcpListener, TcpStream};
use std::sync::mpsc;
use std::time::Duration;

use atelier_ipc::message::*;
use atelier_ipc::server::{ServerConfig, spawn};
use serde_json::{Value, json};

const TOKEN: &str = "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff";

fn start() -> (
    u16,
    mpsc::Receiver<atelier_ipc::server::Incoming>,
    atelier_ipc::server::Broadcaster,
) {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    let (tx, rx) = mpsc::channel();
    let cfg = ServerConfig {
        token: TOKEN.into(),
        protocol_version: 1,
        daemon_version: "0.1.0".into(),
    };
    let b = spawn(listener, cfg, tx);
    (port, rx, b)
}

struct Client {
    w: TcpStream,
    r: BufReader<TcpStream>,
}

impl Client {
    fn connect(port: u16) -> Self {
        let w = TcpStream::connect(("127.0.0.1", port)).unwrap();
        w.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
        let r = BufReader::new(w.try_clone().unwrap());
        Self { w, r }
    }
    fn send(&mut self, v: Value) {
        self.w.write_all(format!("{v}\n").as_bytes()).unwrap();
    }
    fn recv(&mut self) -> Option<Value> {
        let mut line = String::new();
        match self.r.read_line(&mut line) {
            Ok(0) | Err(_) => None,
            Ok(_) => Some(serde_json::from_str(&line).unwrap()),
        }
    }
    fn hello(&mut self, token: &str, version: u32) -> Value {
        self.send(json!({"id":1,"method":"hello","params":{"token":token,"protocol_version":version,"client":"test"}}));
        self.recv().unwrap()
    }
}

#[test]
fn hello_then_forward_and_events() {
    let (port, rx, b) = start();
    let mut c = Client::connect(port);
    let r = c.hello(TOKEN, 1);
    assert_eq!(
        r,
        json!({"id":1,"result":{"protocol_version":1,"daemon_version":"0.1.0"}})
    );

    // 不明な method はサーバーが直接返す
    c.send(json!({"id":2,"method":"foo.bar","params":{}}));
    assert_eq!(c.recv().unwrap()["error"]["code"], "unknown_method");

    // 既知の要求は本体へ渡り、本体が返す
    c.send(json!({"id":3,"method":"keyboard.get","params":{}}));
    let inc = rx.recv_timeout(Duration::from_secs(5)).unwrap();
    assert_eq!((inc.id, inc.request.clone()), (3, Request::KeyboardGet));
    inc.conn.respond(Response::ok(3, &VialMode { active: false }));
    assert_eq!(c.recv().unwrap(), json!({"id":3,"result":{"active":false}}));

    // イベントは認証済みの接続に届く
    b.send(&Event::KeymapChanged(KeyChanged {
        layer: 0,
        row: 1,
        col: 2,
        keycode: 4,
    }));
    assert_eq!(
        c.recv().unwrap(),
        json!({"event":"keymap.changed","data":{"layer":0,"row":1,"col":2,"keycode":4}})
    );
}

#[test]
fn hello_declares_the_caller_and_the_connection_knows_when_it_closes() {
    let (port, rx, _b) = start();
    // 申告なし（古い GUI）は GUI 扱い
    let mut gui = Client::connect(port);
    gui.hello(TOKEN, 1);
    gui.send(json!({"id":2,"method":"keyboard.get","params":{}}));
    let inc = rx.recv_timeout(Duration::from_secs(5)).unwrap();
    assert_eq!(inc.caller, Caller::gui());
    assert!(!inc.caller.is_agentic());

    // CLI で TTY なし → 非対話（エージェント扱い）
    let mut cli = Client::connect(port);
    cli.send(json!({"id":1,"method":"hello","params":{"token":TOKEN,"protocol_version":1,"client":"atelier_cli","kind":"cli","interactive":false}}));
    cli.recv().unwrap();
    cli.send(json!({"id":2,"method":"keyboard.get","params":{}}));
    let inc = rx.recv_timeout(Duration::from_secs(5)).unwrap();
    assert!(inc.caller.is_agentic());
    assert_eq!(inc.caller.source(), HistorySource::Agent);
    let conn = inc.conn.clone();
    assert!(conn.is_alive());
    drop(cli);
    for _ in 0..50 {
        if !conn.is_alive() {
            break;
        }
        std::thread::sleep(Duration::from_millis(50));
    }
    assert!(!conn.is_alive(), "切断を検知できる");

    // CLI で TTY あり + ATELIER_AGENT_SESSION → 非対話扱い
    let mut cli = Client::connect(port);
    cli.send(json!({"id":1,"method":"hello","params":{"token":TOKEN,"protocol_version":1,"client":"atelier_cli","kind":"cli","interactive":true,"agent_session":true}}));
    cli.recv().unwrap();
    cli.send(json!({"id":2,"method":"keyboard.get","params":{}}));
    assert!(
        rx.recv_timeout(Duration::from_secs(5))
            .unwrap()
            .caller
            .is_agentic()
    );
    // TTY ありは対話的
    let mut cli = Client::connect(port);
    cli.send(json!({"id":1,"method":"hello","params":{"token":TOKEN,"protocol_version":1,"client":"atelier_cli","kind":"cli","interactive":true}}));
    cli.recv().unwrap();
    cli.send(json!({"id":2,"method":"keyboard.get","params":{}}));
    let c = rx.recv_timeout(Duration::from_secs(5)).unwrap().caller;
    assert!(!c.is_agentic());
    assert_eq!(c.source(), HistorySource::Cli);
}

#[test]
fn wrong_token_is_rejected_and_disconnected() {
    let (port, _rx, b) = start();
    let mut c = Client::connect(port);
    let r = c.hello("bad", 1);
    assert_eq!(r["error"]["code"], "unauthorized");
    assert!(c.recv().is_none(), "切断されるはず");
    assert!(b.is_empty());
}

#[test]
fn version_mismatch_is_rejected() {
    let (port, _rx, _b) = start();
    let mut c = Client::connect(port);
    let r = c.hello(TOKEN, 2);
    assert_eq!(r["error"]["code"], "version_mismatch");
    assert!(c.recv().is_none());
}

#[test]
fn request_before_hello_is_unauthorized() {
    let (port, rx, _b) = start();
    let mut c = Client::connect(port);
    c.send(json!({"id":1,"method":"keymap.get","params":{}}));
    assert_eq!(c.recv().unwrap()["error"]["code"], "unauthorized");
    assert!(c.recv().is_none());
    assert!(rx.try_recv().is_err(), "未認証の要求は本体へ渡さない");
}

#[test]
fn authenticated_line_limit_fits_an_atpack_but_pre_hello_stays_small() {
    // 認証前は 1 MiB まで（超えたら切断）
    let (port, _rx, _b) = start();
    let mut c = Client::connect(port);
    let pad = "x".repeat(2 * 1024 * 1024);
    let _ = c.w.write_all(
        format!("{{\"id\":1,\"method\":\"hello\",\"params\":{{\"pad\":\"{pad}\"}}}}\n").as_bytes(),
    );
    assert!(c.recv().is_none(), "認証前の長すぎる行は切断される");

    // 認証後は 2 MiB の行（.atpack 並み）も受けて本体へ渡す
    let (port, rx, _b) = start();
    let mut c = Client::connect(port);
    c.hello(TOKEN, 1);
    c.send(json!({"id":2,"method":"bundle.inspect","params":{"pack":{"format":1,"pad":pad}}}));
    let inc = rx.recv_timeout(Duration::from_secs(10)).unwrap();
    assert!(matches!(inc.request, Request::BundleInspect(_)));
}
