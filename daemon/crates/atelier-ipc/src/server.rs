//! 127.0.0.1 の TCP で GUI からの接続を受ける（ipc.md §1・§3）。
//!
//! スレッド構成:
//! - accept スレッド: 接続を待つ（GUI が居なければ accept で寝ているだけ）
//! - 接続ごとに読み取りスレッドと書き込みスレッド
//!
//! `hello`（認証とバージョン確認）・`unknown_method`・`invalid_params` はここで返す。
//! それ以外の要求は [`Incoming`] としてチャネルでデーモン本体に渡し、本体が [`Connection::respond`] で返す。
//! イベントは [`Broadcaster`] から認証済みの全接続に送る。

use std::io::{BufRead, BufReader, Read, Write};
use std::net::{Shutdown, TcpListener, TcpStream};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::mpsc::{self, Receiver, Sender};
use std::sync::{Arc, Mutex};
use std::thread;

use crate::auth::token_eq;
use crate::message::{
    DecodedRequest, ErrorBody, ErrorCode, Event, HelloResult, Request, Response, decode_request,
};

/// 1 行の上限（壊れたクライアントでメモリを食わないため）。
const MAX_LINE: u64 = 1024 * 1024;

/// サーバーの設定。
#[derive(Debug, Clone)]
pub struct ServerConfig {
    pub token: String,
    pub protocol_version: u32,
    pub daemon_version: String,
}

/// 接続1本への送信口。
#[derive(Debug, Clone)]
pub struct Connection {
    id: u64,
    tx: Sender<String>,
}

impl Connection {
    pub fn id(&self) -> u64 {
        self.id
    }

    /// 応答を送る。切断済みなら黙って捨てる（デーモンは切断を異常扱いしない）。
    pub fn respond(&self, response: Response) {
        let _ = self.tx.send(response.encode());
    }
}

/// 認証済みの要求。
#[derive(Debug)]
pub struct Incoming {
    pub conn: Connection,
    pub id: u64,
    pub request: Request,
}

/// 認証済みの全接続にイベントを送る口。
#[derive(Debug, Clone, Default)]
pub struct Broadcaster {
    clients: Arc<Mutex<Vec<Connection>>>,
}

impl Broadcaster {
    pub fn send(&self, event: &Event) {
        let line = event.encode();
        let mut clients = self.clients.lock().unwrap();
        // 送れなかった（切断済みの）接続は外す
        clients.retain(|c| c.tx.send(line.clone()).is_ok());
    }

    fn add(&self, conn: Connection) {
        self.clients.lock().unwrap().push(conn);
    }

    fn remove(&self, id: u64) {
        self.clients.lock().unwrap().retain(|c| c.id != id);
    }

    /// TCP を通さずにイベントを受け取る口を足す（デーモン本体のテスト用）。
    ///
    /// 受け取るのはエンコード済みの1行（改行なし）。id 0 はサーバーが振らない（1 から）ので衝突しない。
    pub fn subscribe(&self) -> Receiver<String> {
        let (tx, rx) = mpsc::channel();
        self.add(Connection { id: 0, tx });
        rx
    }

    /// 接続数（テスト・ログ用）。
    pub fn len(&self) -> usize {
        self.clients.lock().unwrap().len()
    }

    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }
}

/// accept スレッドを起動する。`listener` は `127.0.0.1:0` などで bind 済みのもの。
pub fn spawn(listener: TcpListener, config: ServerConfig, incoming: Sender<Incoming>) -> Broadcaster {
    let broadcaster = Broadcaster::default();
    let b = broadcaster.clone();
    let config = Arc::new(config);
    let next_id = Arc::new(AtomicU64::new(1));
    thread::Builder::new()
        .name("ipc-accept".into())
        .spawn(move || {
            for stream in listener.incoming() {
                match stream {
                    Ok(stream) => {
                        let id = next_id.fetch_add(1, Ordering::Relaxed);
                        let (config, incoming, b) = (config.clone(), incoming.clone(), b.clone());
                        let _ = thread::Builder::new()
                            .name(format!("ipc-conn-{id}"))
                            .spawn(move || handle_connection(id, stream, &config, &incoming, &b));
                    }
                    Err(e) => log::warn!("IPC の accept に失敗: {e}"),
                }
            }
        })
        .expect("IPC スレッドを起動できません");
    broadcaster
}

fn spawn_writer(mut stream: TcpStream, rx: Receiver<String>) {
    let _ = thread::Builder::new().name("ipc-writer".into()).spawn(move || {
        for line in rx {
            if stream.write_all(line.as_bytes()).is_err() || stream.write_all(b"\n").is_err() {
                break;
            }
            let _ = stream.flush();
        }
        let _ = stream.shutdown(Shutdown::Both);
    });
}

/// 1 行読む。EOF なら `None`。
fn read_line(reader: &mut impl BufRead) -> Option<String> {
    let mut buf = Vec::new();
    match reader.by_ref().take(MAX_LINE).read_until(b'\n', &mut buf) {
        Ok(0) | Err(_) => None,
        Ok(_) => {
            if buf.last() != Some(&b'\n') && buf.len() as u64 >= MAX_LINE {
                log::warn!("IPC: 1 行が長すぎるので切断します");
                return None;
            }
            Some(
                String::from_utf8_lossy(&buf)
                    .trim_end_matches(['\r', '\n'])
                    .to_owned(),
            )
        }
    }
}

fn handle_connection(
    id: u64,
    stream: TcpStream,
    config: &ServerConfig,
    incoming: &Sender<Incoming>,
    broadcaster: &Broadcaster,
) {
    let Ok(write_half) = stream.try_clone() else {
        return;
    };
    let (tx, rx) = mpsc::channel::<String>();
    spawn_writer(write_half, rx);
    let conn = Connection { id, tx };
    let mut reader = BufReader::new(stream);
    let mut authed = false;

    while let Some(line) = read_line(&mut reader) {
        if line.trim().is_empty() {
            continue;
        }
        let decoded = match decode_request(&line) {
            Ok(d) => d,
            Err(e) => {
                // id すら読めないので応答できない
                log::warn!("IPC: 読めない行を捨てました: {e}");
                continue;
            }
        };

        if !authed {
            // 最初の要求は必ず hello（§3）
            match decoded {
                DecodedRequest::Ok {
                    id: rid,
                    request: Request::Hello(p),
                } => {
                    if !token_eq(&p.token, &config.token) {
                        conn.respond(Response::err(
                            rid,
                            ErrorBody::new(ErrorCode::Unauthorized, "token mismatch"),
                        ));
                        break;
                    }
                    if p.protocol_version != config.protocol_version {
                        conn.respond(Response::err(
                            rid,
                            ErrorBody::new(
                                ErrorCode::VersionMismatch,
                                format!(
                                    "daemon speaks protocol {}, client speaks {}",
                                    config.protocol_version, p.protocol_version
                                ),
                            ),
                        ));
                        break;
                    }
                    conn.respond(Response::ok(
                        rid,
                        &HelloResult {
                            protocol_version: config.protocol_version,
                            daemon_version: config.daemon_version.clone(),
                        },
                    ));
                    log::info!("IPC: 接続 {id} を認証しました（client={}）", p.client);
                    authed = true;
                    broadcaster.add(conn.clone());
                }
                DecodedRequest::Ok { id: rid, .. } | DecodedRequest::Invalid { id: rid, .. } => {
                    conn.respond(Response::err(
                        rid,
                        ErrorBody::new(ErrorCode::Unauthorized, "hello required first"),
                    ));
                    break;
                }
            }
            continue;
        }

        match decoded {
            DecodedRequest::Invalid { id: rid, error } => conn.respond(Response::err(rid, error)),
            DecodedRequest::Ok {
                id: rid,
                request: Request::Hello(_),
            } => {
                conn.respond(Response::err(
                    rid,
                    ErrorBody::new(ErrorCode::InvalidParams, "already authenticated"),
                ));
            }
            DecodedRequest::Ok { id: rid, request } => {
                if incoming
                    .send(Incoming {
                        conn: conn.clone(),
                        id: rid,
                        request,
                    })
                    .is_err()
                {
                    conn.respond(Response::err(
                        rid,
                        ErrorBody::new(ErrorCode::Internal, "daemon is shutting down"),
                    ));
                }
            }
        }
    }

    broadcaster.remove(id);
    // conn（送信口）がここで落ちると書き込みスレッドも終わる
    log::info!("IPC: 接続 {id} が切れました");
}
