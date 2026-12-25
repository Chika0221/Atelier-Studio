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
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::mpsc::{self, Receiver, Sender};
use std::sync::{Arc, Mutex};
use std::thread;

use crate::auth::token_eq;
use crate::message::{
    Caller, ClientKind, DecodedRequest, ErrorBody, ErrorCode, Event, HelloResult, Request, Response,
    decode_request,
};

/// 認証前（`hello` まで）の 1 行の上限（壊れたクライアントでメモリを食わないため）。
const MAX_LINE: u64 = 1024 * 1024;
/// 認証後の 1 行の上限。`.atpack`（最大 32 MiB。ipc.md §4.28）を `bundle.inspect` / `bundle.import` で運べる大きさ。
const MAX_LINE_AUTHED: u64 = 40 * 1024 * 1024;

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
    /// `hello` で設定 GUI と申告した接続か（トレイが GUI を二重に起動しないため）。
    gui: bool,
    /// 接続が生きているか。`Arc` なので clone しても同じ旗を見る（Dart の共有オブジェクトの参照に近い）。
    alive: Arc<AtomicBool>,
}

impl Connection {
    pub fn id(&self) -> u64 {
        self.id
    }

    /// 接続がまだ生きているか（承認待ちの CLI が切れていないかを見るため）。
    pub fn is_alive(&self) -> bool {
        self.alive.load(Ordering::Relaxed)
    }

    /// TCP を通さない接続と、その受け口（デーモン本体のテスト用。受け口が落ちるまで `is_alive` は `true`）。
    ///
    /// 受け取るのはエンコード済みの1行（改行なし）。
    pub fn pair() -> (Self, Receiver<String>) {
        let (tx, rx) = mpsc::channel();
        (
            Self {
                id: 0,
                tx,
                gui: false,
                alive: Arc::new(AtomicBool::new(true)),
            },
            rx,
        )
    }

    /// 呼び出し元が切れたことにする（テスト用）。
    pub fn close(&self) {
        self.alive.store(false, Ordering::Relaxed);
    }

    /// 切れた接続（`respond` は黙って捨てる）。
    pub fn detached() -> Self {
        let (conn, _rx) = Self::pair();
        conn.close();
        conn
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
    /// hello で申告された呼び出し元。
    pub caller: Caller,
}

/// 接続の有無が変わったときに呼ぶ関数。鍵を持ったまま呼ぶので、中では合図を送るだけにすること。
type PresenceListener = Box<dyn Fn(bool) + Send>;

#[derive(Default)]
struct Clients {
    list: Vec<Connection>,
    listeners: Vec<PresenceListener>,
}

/// 認証済みの全接続にイベントを送る口。
#[derive(Clone, Default)]
pub struct Broadcaster {
    clients: Arc<Mutex<Clients>>,
}

impl std::fmt::Debug for Broadcaster {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "Broadcaster({} clients)", self.len())
    }
}

impl Broadcaster {
    pub fn send(&self, event: &Event) {
        let line = event.encode();
        // 送れなかった（切断済みの）接続は外す
        self.update(|list| list.retain(|c| c.tx.send(line.clone()).is_ok()));
    }

    /// 設定 GUI が繋がっているか。
    pub fn has_gui(&self) -> bool {
        let clients = self.clients.lock().unwrap();
        clients.list.iter().any(|c| c.gui && c.is_alive())
    }

    /// 接続が1つでもあるかを知らせてもらう。登録した時点の値で1回呼び、以後は変わるたびに呼ぶ。
    pub fn on_presence(&self, listener: impl Fn(bool) + Send + 'static) {
        let mut clients = self.clients.lock().unwrap();
        listener(!clients.list.is_empty());
        clients.listeners.push(Box::new(listener));
    }

    /// 接続の一覧を書き換え、有無が変わったら知らせる（同じ鍵の中なので、順序は入れ替わらない）。
    fn update(&self, change: impl FnOnce(&mut Vec<Connection>)) {
        let mut clients = self.clients.lock().unwrap();
        let before = !clients.list.is_empty();
        change(&mut clients.list);
        let after = !clients.list.is_empty();
        if before != after {
            clients.listeners.iter().for_each(|l| l(after));
        }
    }

    fn add(&self, conn: Connection) {
        self.update(|list| list.push(conn));
    }

    fn remove(&self, id: u64) {
        self.update(|list| list.retain(|c| c.id != id));
    }

    /// TCP を通さずにイベントを受け取る口を足す（デーモン本体のテスト用）。
    ///
    /// 受け取るのはエンコード済みの1行（改行なし）。id 0 はサーバーが振らない（1 から）ので衝突しない。
    pub fn subscribe(&self) -> Receiver<String> {
        self.subscribe_as(ClientKind::Cli)
    }

    /// 種類を指定した [`Self::subscribe`]（GUI が繋がっている状況のテスト用）。
    pub fn subscribe_as(&self, kind: ClientKind) -> Receiver<String> {
        let (tx, rx) = mpsc::channel();
        self.add(Connection {
            id: 0,
            tx,
            gui: kind == ClientKind::Gui,
            alive: Arc::new(AtomicBool::new(true)),
        });
        rx
    }

    /// 接続数（テスト・ログ用）。
    pub fn len(&self) -> usize {
        self.clients.lock().unwrap().list.len()
    }

    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }
}

/// accept スレッドを起動する。`listener` は `127.0.0.1:0` などで bind 済みのもの。
///
/// `T: From<Incoming>` は「要求を包める型なら何でもよい」という指定。デーモンはトレイの操作も同じチャネルに
/// 流すので、[`Incoming`] を含む別の型を受け口にできる。`Send + 'static` は別スレッドへ渡せる型の条件。
pub fn spawn<T>(listener: TcpListener, config: ServerConfig, incoming: Sender<T>) -> Broadcaster
where
    T: From<Incoming> + Send + 'static,
{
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
fn read_line(reader: &mut impl BufRead, max: u64) -> Option<String> {
    let mut buf = Vec::new();
    match reader.by_ref().take(max).read_until(b'\n', &mut buf) {
        Ok(0) | Err(_) => None,
        Ok(_) => {
            if buf.last() != Some(&b'\n') && buf.len() as u64 >= max {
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

fn handle_connection<T: From<Incoming>>(
    id: u64,
    stream: TcpStream,
    config: &ServerConfig,
    incoming: &Sender<T>,
    broadcaster: &Broadcaster,
) {
    let Ok(write_half) = stream.try_clone() else {
        return;
    };
    let (tx, rx) = mpsc::channel::<String>();
    spawn_writer(write_half, rx);
    let mut conn = Connection {
        id,
        tx,
        gui: false,
        alive: Arc::new(AtomicBool::new(true)),
    };
    let mut reader = BufReader::new(stream);
    let mut authed = false;
    let mut caller = Caller::default();

    while let Some(line) = read_line(&mut reader, if authed { MAX_LINE_AUTHED } else { MAX_LINE }) {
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
                    caller = p.caller();
                    log::info!("IPC: 接続 {id} を認証しました（client={}, {caller:?}）", p.client);
                    authed = true;
                    conn.gui = caller.kind == ClientKind::Gui;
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
                let message = Incoming {
                    conn: conn.clone(),
                    id: rid,
                    request,
                    caller,
                };
                if incoming.send(message.into()).is_err() {
                    conn.respond(Response::err(
                        rid,
                        ErrorBody::new(ErrorCode::Internal, "daemon is shutting down"),
                    ));
                }
            }
        }
    }

    conn.alive.store(false, Ordering::Relaxed);
    broadcaster.remove(id);
    // conn（送信口）がここで落ちると書き込みスレッドも終わる
    log::info!("IPC: 接続 {id} が切れました");
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn presence_is_reported_only_when_it_changes() {
        let broadcaster = Broadcaster::default();
        let (tx, rx) = mpsc::channel();
        broadcaster.on_presence(move |watched| {
            let _ = tx.send(watched);
        });
        let first = broadcaster.subscribe();
        let second = broadcaster.subscribe();
        assert_eq!(rx.try_iter().collect::<Vec<_>>(), [false, true]);
        // id 0 の口はまとめて外れる
        broadcaster.remove(0);
        assert_eq!(rx.try_iter().collect::<Vec<_>>(), [false]);
        drop((first, second));
    }
}
