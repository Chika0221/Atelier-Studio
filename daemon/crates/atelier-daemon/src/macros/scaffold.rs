//! ユーザー定義アクションのひな形づくり（ipc.md §4.31）。
//!
//! `<config>/actions/<id>/` に `action.atact` と `run.sh` を書くだけ。作ったものは**未承認**で、
//! 中身の編集は人が（アプリの外で）する。承認は §4.15 の plan → apply を通る。

use atelier_core::macros::{is_valid_id, parse_action_file};
use atelier_ipc::message::{
    ActionChanged, ActionCreateParams, ActionCreateResult, ApprovalStatus, ErrorBody, ErrorCode, Event,
};
use serde::Serialize;
use serde_json::Value;

use super::store::{ACTION_FILE, write_atomic};
use super::{MacroService, err, io_err};

/// ひな形のスクリプトのファイル名（`run.linux` に書く）。
pub const SCRIPT_FILE: &str = "run.sh";

/// `run.sh` のひな形。引数 `message` を環境変数で受けて通知する例。
pub const RUN_SH_TEMPLATE: &str = r#"#!/bin/sh
# Atelier Studio のユーザー定義アクションのスクリプトです（`sh run.sh` で実行されます）。
#
# 引数は環境変数で渡ります。
#   action.atact の params に書いた引数 message は、環境変数 ATELIER_ARG_MESSAGE で読めます
#   （名前を大文字にして ATELIER_ARG_ を付けたもの）。
#
# 引数をシェルの文字列に埋め込まないでください。
#   "echo $ATELIER_ARG_MESSAGE" や eval に渡すと、値の中身がコマンドとして実行されるおそれがあります。
#   必ず "$ATELIER_ARG_MESSAGE" のようにダブルクォートで囲んで、引数として渡してください。
#
# このフォルダのファイルを書き換えると、承認が外れて実行できなくなります。
#   変更したら、アプリのマクロ画面の［アクション］で内容を確かめて、もう一度承認してください。

set -eu

# 例: デスクトップ通知を出す（`--` は、メッセージが `-` で始まっても引数として扱わせるため）
notify-send -- "Atelier Studio" "$ATELIER_ARG_MESSAGE"
"#;

/// `action.atact` の全文。`format` を先頭に、2 スペースの字下げ、末尾に改行。
pub fn render_action_file(name: &str, description: Option<&str>) -> String {
    #[derive(Serialize)]
    struct Param {
        name: &'static str,
        #[serde(rename = "type")]
        kind: &'static str,
        required: bool,
        description: &'static str,
    }
    #[derive(Serialize)]
    struct Run {
        linux: &'static str,
    }
    #[derive(Serialize)]
    struct File<'a> {
        format: u64,
        name: &'a str,
        #[serde(skip_serializing_if = "Option::is_none")]
        description: Option<&'a str>,
        params: [Param; 1],
        run: Run,
    }
    let mut s = serde_json::to_string_pretty(&File {
        format: atelier_core::macros::FORMAT_VERSION,
        name,
        description,
        params: [Param {
            name: "message",
            kind: "string",
            required: true,
            description: "通知に出すメッセージ（例の引数。不要なら消してください）",
        }],
        run: Run { linux: SCRIPT_FILE },
    })
    .expect("serialize");
    s.push('\n');
    s
}

impl MacroService {
    /// §4.31 `action.create`。ひな形を書く。承認記録は作らない（古い記録が残っていれば消す）。
    pub(super) fn create_action(&mut self, p: ActionCreateParams) -> Result<ActionCreateResult, ErrorBody> {
        if !is_valid_id(&p.id) {
            return Err(err(
                ErrorCode::InvalidParams,
                format!(
                    "id が使えません: {}（英小文字・数字で始まる英小文字・数字・_ ・- の 64 文字以内）",
                    p.id
                ),
            ));
        }
        let name = p.name.trim();
        let description = p.description.as_deref().map(str::trim).filter(|d| !d.is_empty());
        let atact = render_action_file(name, description);
        // 書く前に、ActionFile として読めることを確かめる（名前の長さ・説明の長さなど）
        let v: Value = serde_json::from_str(&atact).map_err(|e| err(ErrorCode::Internal, e.to_string()))?;
        parse_action_file(&v).map_err(|e| err(ErrorCode::InvalidParams, e))?;

        let dir = self.store.action_dir(&p.id);
        // create_dir は「無ければ作る」を1回で行う（既にあれば失敗＝何も書かない）。リンクでも同じ
        std::fs::create_dir_all(self.store.actions_dir()).map_err(io_err)?;
        if let Err(e) = std::fs::create_dir(&dir) {
            return Err(if e.kind() == std::io::ErrorKind::AlreadyExists {
                err(
                    ErrorCode::Conflict,
                    format!("アクション {} は既にあります。何も書いていません", p.id),
                )
            } else {
                io_err(e)
            });
        }
        let written = write_atomic(&dir, &dir.join(ACTION_FILE), atact.as_bytes())
            .and_then(|()| write_atomic(&dir, &dir.join(SCRIPT_FILE), RUN_SH_TEMPLATE.as_bytes()));
        if let Err(e) = written {
            let _ = self.store.remove_action_dir(&p.id);
            return Err(io_err(e));
        }

        // 同じ ID の古い承認記録が残っていても、ひな形は承認済みにならない
        let mut approvals = self.store.load_approvals();
        if approvals.actions.remove(&p.id).is_some()
            && let Err(e) = self.store.save_approvals(&approvals)
        {
            // 記録が残っていても、中身のハッシュが違えば動かない（modified）
            log::warn!("ひな形の作成後に承認記録を更新できませんでした: {e}");
        }

        log::info!("アクション {} のひな形を作りました（未承認）", p.id);
        self.broadcaster.send(&Event::ActionChanged(ActionChanged {
            id: p.id.clone(),
            status: ApprovalStatus::Unapproved,
            message: Some("ひな形を作りました。編集して承認が必要です".into()),
        }));
        Ok(ActionCreateResult {
            id: p.id,
            status: ApprovalStatus::Unapproved,
            dir: dir.display().to_string(),
        })
    }
}
