//! デーモンへの接続（`daemon.json` の読み込み・hello・要求と応答）。GUI と同じ IPC を話す。

use std::io::{BufRead, BufReader, Write};
use std::net::TcpStream;
use std::path::{Path, PathBuf};

use atelier_ipc::PROTOCOL_VERSION;
use atelier_ipc::auth::{CONNECTION_FILE_NAME, ConnectionFile};
use atelier_ipc::message::{ClientKind, Event, HelloParams, Request, Response, encode_request};
use serde_json::Value;

use crate::caller::CallerInfo;
use crate::error::CliError;

/// 設定ディレクトリ（デーモンと同じ決め方。`ATELIER_CONFIG_DIR` を優先）。
pub fn config_dir(env_dir: Option<std::ffi::OsString>) -> Option<PathBuf> {
    if let Some(dir) = env_dir.filter(|v| !v.is_empty()) {
        return Some(PathBuf::from(dir));
    }
    dirs::config_dir().map(|d| d.join("atelier"))
}

pub struct Client {
    reader: BufReader<TcpStream>,
    writer: TcpStream,
    next_id: u64,
    /// hello で返ったデーモンのバージョン（`atelier diag` が出す）。
    pub daemon_version: String,
}

impl Client {
    /// `daemon.json` を読んで接続し、hello で呼び出し元を申告する。
    pub fn connect(dir: &Path, caller: CallerInfo) -> Result<Self, CliError> {
        let path = dir.join(CONNECTION_FILE_NAME);
        let text = std::fs::read_to_string(&path).map_err(|e| {
            CliError::unreachable(format!("接続ファイル {} を読めません: {e}", path.display()))
        })?;
        let file: ConnectionFile = serde_json::from_str(&text).map_err(|e| {
            CliError::unreachable(format!("接続ファイル {} が壊れています: {e}", path.display()))
        })?;
        let writer = TcpStream::connect(("127.0.0.1", file.port)).map_err(|e| {
            CliError::unreachable(format!("デーモン（ポート {}）に繋がりません: {e}", file.port))
        })?;
        let reader = BufReader::new(
            writer
                .try_clone()
                .map_err(|e| CliError::unreachable(e.to_string()))?,
        );
        let mut client = Self {
            reader,
            writer,
            next_id: 1,
            daemon_version: String::new(),
        };
        let hello = Request::Hello(HelloParams {
            token: file.token,
            protocol_version: PROTOCOL_VERSION,
            client: "atelier_cli".into(),
            kind: Some(ClientKind::Cli),
            interactive: Some(caller.interactive),
            agent_session: Some(caller.agent_session),
        });
        let result = client.call(&hello, &mut |_| {})?;
        if let Some(v) = result.get("daemon_version").and_then(Value::as_str) {
            v.clone_into(&mut client.daemon_version);
        }
        Ok(client)
    }

    /// 要求を送り、同じ `id` の応答が来るまで待つ。間に届いたイベントは `on_event` に渡す。
    pub fn call(&mut self, request: &Request, on_event: &mut dyn FnMut(&Event)) -> Result<Value, CliError> {
        let id = self.next_id;
        self.next_id += 1;
        let mut line = encode_request(id, request);
        line.push('\n');
        self.writer
            .write_all(line.as_bytes())
            .map_err(|e| CliError::unreachable(format!("デーモンへ送れません: {e}")))?;
        loop {
            let Some(text) = self.read_line()? else {
                return Err(CliError::unreachable("デーモンとの接続が切れました"));
            };
            let Ok(value) = serde_json::from_str::<Value>(&text) else {
                continue;
            };
            if value.get("event").is_some() {
                if let Ok(ev) = Event::decode(&text) {
                    on_event(&ev);
                }
                continue;
            }
            match Response::decode(&text) {
                Ok(r) if r.id == id => return r.outcome.map_err(CliError::from),
                _ => continue,
            }
        }
    }

    /// 1行読む。切断なら `None`（`watch` が使う）。
    pub fn read_line(&mut self) -> Result<Option<String>, CliError> {
        let mut buf = String::new();
        match self.reader.read_line(&mut buf) {
            Ok(0) => Ok(None),
            Ok(_) => Ok(Some(buf.trim_end_matches(['\r', '\n']).to_owned())),
            Err(e) => Err(CliError::unreachable(format!("デーモンから読めません: {e}"))),
        }
    }
}
