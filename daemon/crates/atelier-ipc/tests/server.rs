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
