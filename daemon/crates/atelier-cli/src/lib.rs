//! CLI `atelier`。デーモンの IPC（`protocol/ipc.md`）を話す薄いクライアント。**HID には触らない**。
//!
//! - [`caller`] — 呼び出し元（TTY の有無・`ATELIER_AGENT_SESSION`）の判定
//! - [`client`] — `daemon.json` を読んで接続し、hello で申告する
//! - [`yaml`] — キーマップの YAML（export / diff / apply の元）
//! - [`commands`] — 各コマンド
//! - [`macro_commands`] / [`macro_yaml`] — `atelier macro` とその YAML
//! - [`layout_commands`] — `atelier layout` / `keymap show`（[`geometry`] で並べて [`ascii`] で描く）
//! - [`keycode_commands`] — `atelier keycodes`
//! - [`device_commands`] — `atelier diag` / `vial-mode` / `audio sessions`
//! - [`error`] — エラーと終了コード
//! - [`guide`] — `atelier guide`（エージェント向けの使い方。説明の本文はここに一本化）

pub mod ascii;
pub mod caller;
pub mod client;
pub mod commands;
pub mod device_commands;
pub mod error;
pub mod geometry;
pub mod guide;
pub mod keycode_commands;
pub mod layout_commands;
pub mod macro_commands;
pub mod macro_yaml;
pub mod yaml;

use std::ffi::OsString;
use std::io::{BufRead, Write};
use std::path::PathBuf;

use clap::{Parser, Subcommand};

use crate::caller::CallerInfo;
use crate::commands::{CmdResult, Ctx};
use crate::error::exit;

const EXAMPLES: &str = "\
使い方の例（エージェント向けの詳しい説明は `atelier guide`）:
  atelier keymap show --layer 0      配列図の形でキーマップを見る
  atelier keymap export -o km.yaml   実機を YAML に書き出す（revision つき）
  atelier keymap diff km.yaml        書いたらどうなるか・安全装置の結果を見る
  atelier keymap apply km.yaml       差分だけ書く（非対話ならデスクトップの承認を待つ）
  atelier undo                       直前の書き込みを戻す
  atelier macro export hello -o m.yaml  マクロを YAML に書き出す
  atelier macro apply m.yaml         保存する（対話的でもデスクトップの承認を待つ）
  atelier keymap apply km.yaml --no-wait  承認を待たず、承認待ちの ID だけ返す
  atelier pending status p1          承認待ちの結果を見る

終了コード: 0 成功 / 1 その他 / 2 引数の誤り / 3 デーモンに繋がらない / 4 キーボードが無い /
5 Vialモード中 / 6 承認が却下された / 7 承認待ちがタイムアウト / 8 安全装置に止められた / 9 競合";

#[derive(Parser)]
#[command(name = "atelier", version, about = "Atelier キーボードの CLI（デーモン経由でキーマップとマクロを読み書きする）", after_help = EXAMPLES)]
struct Cli {
    /// 機械向けの JSON で出力する（環境変数 ATELIER_OUTPUT=json でも切り替えられる）
    #[arg(long, global = true)]
    json: bool,
    #[command(subcommand)]
    command: Cmd,
}

#[derive(Subcommand)]
enum Cmd {
    /// 接続・Vialモード・承認待ち・変更履歴の状態
    Status,
    /// イベント（挿抜・キーマップの変更・承認結果など）を JSON Lines で流し続ける。打鍵の中身は流れない
    Watch,
    /// 監査ログ（誰が・いつ・何を変えたか）
    #[command(
        after_help = "例:\n  atelier log --limit 20\n  atelier log --since 2026-12-19T00:00:00Z --json"
    )]
    Log {
        /// この時刻（RFC 3339、UTC）以降だけ
        #[arg(long)]
        since: Option<String>,
        /// 新しい方から数えた件数（既定 100）
        #[arg(long)]
        limit: Option<u32>,
    },
    /// 診断（HID・udev・uinput・音声と、CLI / デーモンのバージョン）
    Diag,
    /// 配列図のキー一覧（座標・位置・左右の目安・レイヤー0 のキー）
    Layout,
    /// 名前で書けるキーコードの一覧（キーボードが無くても使える）
    #[command(after_help = "例:\n  atelier keycodes --search 音量\n  atelier keycodes --search MO --json")]
    Keycodes {
        /// 名前・説明・番号に含まれる語で絞る
        #[arg(long, value_name = "語")]
        search: Option<String>,
    },
    /// Vialモードの切り替え（Vial を使う間、デーモンがキーボードを手放す）
    #[command(subcommand, name = "vial-mode")]
    VialMode(VialModeCmd),
    /// 音声（読み取りだけ。音量の変更は設定 GUI から）
    #[command(subcommand)]
    Audio(AudioCmd),
    /// エージェント向けの使い方（Markdown）
    Guide,
    /// キーマップの操作
    #[command(subcommand)]
    Keymap(KeymapCmd),
    /// マクロの操作（保存と削除はデスクトップの承認を待つ）
    #[command(subcommand)]
    Macro(MacroCmd),
    /// 直前の書き込みを戻す（非対話でも承認は要らない）
    #[command(after_help = "例:\n  atelier undo\n  atelier undo --yes")]
    Undo {
        /// 端末での y/N の確認を省く（非対話では無視される）
        #[arg(long, short)]
        yes: bool,
    },
    /// 戻した変更をやり直す（非対話ならデスクトップの承認を待つ）
    Redo {
        /// 端末での y/N の確認を省く（非対話では無視される）
        #[arg(long, short)]
        yes: bool,
        /// 承認を待つ最大秒数（既定 120）
        #[arg(long)]
        timeout: Option<u32>,
        /// 承認を待たず、承認待ちの ID だけを返して終わる（結果は `atelier pending status <id>`）
        #[arg(long)]
        no_wait: bool,
    },
    /// 変更履歴の一覧
    History {
        /// 新しい方から数えた件数
        #[arg(long)]
        limit: Option<usize>,
    },
    /// 承認待ち（見るだけ。承認・却下はデスクトップの Atelier でする）
    #[command(subcommand)]
    Pending(PendingCmd),
}

#[derive(Subcommand)]
enum VialModeCmd {
    /// Vialモードに入る（試し打ち中なら先に元に戻す）
    On,
    /// Vialモードを抜けて、キーボードを開き直す
    Off,
}

#[derive(Subcommand)]
enum AudioCmd {
    /// 再生中のアプリの一覧
    Sessions,
}

#[derive(Subcommand)]
enum MacroCmd {
    /// マクロの一覧（承認の状態つき）
    #[command(after_help = "例:\n  atelier macro list --json")]
    List,
    /// マクロの中身と状態を見る
    #[command(after_help = "例:\n  atelier macro show hello")]
    Show { id: String },
    /// マクロを YAML で書き出す（revision つき）
    #[command(after_help = "例:\n  atelier macro export hello -o hello.yaml")]
    Export {
        id: String,
        /// 書き出すファイル（省略したら標準出力）
        #[arg(short, long)]
        output: Option<PathBuf>,
    },
    /// YAML と保存されているマクロの差分を見る（書かない）
    #[command(after_help = "例:\n  atelier macro diff hello.yaml")]
    Diff { file: PathBuf },
    /// YAML の内容で新規作成・更新する（対話的でもデスクトップでの承認を待つ）
    #[command(
        after_help = "例:\n  atelier macro apply hello.yaml\n  atelier macro apply hello.yaml --timeout 300"
    )]
    Apply {
        file: PathBuf,
        /// 指定しても承認は飛ばせない
        #[arg(long, short)]
        yes: bool,
        /// 承認を待つ最大秒数（既定 120）
        #[arg(long)]
        timeout: Option<u32>,
        /// 承認を待たず、承認待ちの ID だけを返して終わる（結果は `atelier pending status <id>`）
        #[arg(long)]
        no_wait: bool,
    },
    /// マクロを削除する（対話的でもデスクトップでの承認を待つ）
    #[command(after_help = "例:\n  atelier macro delete hello")]
    Delete {
        id: String,
        /// 指定しても承認は飛ばせない
        #[arg(long, short)]
        yes: bool,
        /// 承認を待つ最大秒数（既定 120）
        #[arg(long)]
        timeout: Option<u32>,
        /// 承認を待たず、承認待ちの ID だけを返して終わる（結果は `atelier pending status <id>`）
        #[arg(long)]
        no_wait: bool,
    },
    /// 承認済みのマクロを1回実行する（非対話なら毎回デスクトップでの承認を待つ）
    #[command(after_help = "例:\n  atelier macro test hello")]
    Test {
        id: String,
        /// 指定しても承認は飛ばせない
        #[arg(long, short)]
        yes: bool,
        /// 承認を待つ最大秒数（既定 120。非対話のときだけ）
        #[arg(long)]
        timeout: Option<u32>,
        /// 承認を待たず、承認待ちの ID だけを返して終わる（結果は `atelier pending status <id>`）
        #[arg(long)]
        no_wait: bool,
    },
}

#[derive(Subcommand)]
enum PendingCmd {
    /// 承認待ちの一覧
    List,
    /// `--no-wait` などで入れた承認待ちの結果（pending / approved は 0、却下 6、期限切れ 7、失敗 1）
    #[command(after_help = "例:\n  atelier pending status p1\n  atelier pending status p1 --json")]
    Status { id: String },
}

#[derive(Subcommand)]
enum KeymapCmd {
    /// 配列図の形でキーマップを表示する
    #[command(after_help = "例:\n  atelier keymap show\n  atelier keymap show --layer 1")]
    Show {
        /// このレイヤーだけ（省略したら全レイヤー）
        #[arg(long)]
        layer: Option<u8>,
    },
    /// 実機のキーマップを YAML で書き出す（revision つき）
    #[command(after_help = "例:\n  atelier keymap export -o km.yaml")]
    Export {
        /// 書き出すファイル（省略したら標準出力）
        #[arg(short, long)]
        output: Option<PathBuf>,
    },
    /// YAML と実機の差分を見る（書かない）。安全装置の結果も出る
    #[command(after_help = "例:\n  atelier keymap diff km.yaml --json")]
    Diff { file: PathBuf },
    /// YAML との差分だけを書く。非対話ならデスクトップでの承認を待つ
    #[command(
        after_help = "例:\n  atelier keymap apply km.yaml\n  atelier keymap apply km.yaml --timeout 300\n  atelier keymap apply km.yaml --trial      60 秒だけ試す\n  atelier keymap apply km.yaml --trial 120"
    )]
    Apply {
        file: PathBuf,
        /// 端末での y/N の確認を省く（非対話では無視される）
        #[arg(long, short)]
        yes: bool,
        /// 承認を待つ最大秒数（既定 120）
        #[arg(long)]
        timeout: Option<u32>,
        /// 承認を待たず、承認待ちの ID だけを返して終わる（結果は `atelier pending status <id>`）
        #[arg(long)]
        no_wait: bool,
        /// 試し打ち。この秒数（5〜600、省略時 60）のうちに GUI かトレイで［維持］されなければ元に戻す
        #[arg(
            long,
            value_name = "秒",
            num_args = 0..=1,
            default_missing_value = "60",
            value_parser = clap::value_parser!(u32).range(5..=600)
        )]
        trial: Option<u32>,
    },
    /// 1キーだけ書き換える（内部的には1件の apply）
    #[command(after_help = "例:\n  atelier keymap set 0 3,1 KC_LCTL")]
    Set {
        layer: u8,
        /// `<row>,<col>`（マトリクス座標）
        pos: String,
        /// `KC_A` / `MO(1)` / `0x7E40`
        keycode: String,
        #[arg(long, short)]
        yes: bool,
        #[arg(long)]
        timeout: Option<u32>,
        /// 承認を待たず、承認待ちの ID だけを返して終わる（結果は `atelier pending status <id>`）
        #[arg(long)]
        no_wait: bool,
    },
}

/// 環境から読む値（テストで差し替える）。
pub struct Env {
    pub stdin_is_tty: bool,
    pub agent_session: Option<String>,
    pub output: Option<String>,
    pub config_dir: Option<OsString>,
}

impl Env {
    /// 本物の環境。
    pub fn from_process() -> Self {
        use std::io::IsTerminal;
        Self {
            stdin_is_tty: std::io::stdin().is_terminal(),
            agent_session: std::env::var("ATELIER_AGENT_SESSION").ok(),
            output: std::env::var("ATELIER_OUTPUT").ok(),
            config_dir: std::env::var_os("ATELIER_CONFIG_DIR"),
        }
    }
}

/// 実行して終了コードを返す。
pub fn run(
    args: impl IntoIterator<Item = OsString>,
    env: Env,
    out: &mut dyn Write,
    err: &mut dyn Write,
    input: &mut dyn BufRead,
) -> i32 {
    let cli = match Cli::try_parse_from(args) {
        Ok(c) => c,
        Err(e) => {
            // --help / --version は成功、それ以外は引数の誤り（終了コード 2）
            let code = if e.use_stderr() { exit::USAGE } else { exit::OK };
            let text = e.to_string();
            let _ = if e.use_stderr() {
                write!(err, "{text}")
            } else {
                write!(out, "{text}")
            };
            return code;
        }
    };
    let json = cli.json
        || env
            .output
            .as_deref()
            .is_some_and(|v| v.eq_ignore_ascii_case("json"));
    let Some(dir) = client::config_dir(env.config_dir.clone()) else {
        let mut ctx_err = Vec::new();
        let _ = writeln!(ctx_err, "設定ディレクトリが分かりません");
        let _ = err.write_all(&ctx_err);
        return exit::OTHER;
    };
    let mut ctx = Ctx {
        json,
        caller: CallerInfo::new(env.stdin_is_tty, env.agent_session.as_deref()),
        dir,
        out,
        err,
        input,
    };
    let result: CmdResult = match cli.command {
        Cmd::Status => commands::status(&mut ctx),
        Cmd::Watch => commands::watch(&mut ctx),
        Cmd::Log { since, limit } => commands::log(&mut ctx, since, limit),
        Cmd::Guide => commands::guide(&mut ctx),
        Cmd::Diag => device_commands::diag(&mut ctx),
        Cmd::Layout => layout_commands::layout(&mut ctx),
        Cmd::Keycodes { search } => keycode_commands::keycodes(&mut ctx, search),
        Cmd::VialMode(VialModeCmd::On) => device_commands::vial_mode(&mut ctx, true),
        Cmd::VialMode(VialModeCmd::Off) => device_commands::vial_mode(&mut ctx, false),
        Cmd::Audio(AudioCmd::Sessions) => device_commands::audio_sessions(&mut ctx),
        Cmd::Keymap(KeymapCmd::Show { layer }) => layout_commands::keymap_show(&mut ctx, layer),
        Cmd::Keymap(KeymapCmd::Export { output }) => commands::keymap_export(&mut ctx, output),
        Cmd::Keymap(KeymapCmd::Diff { file }) => commands::keymap_diff(&mut ctx, file),
        Cmd::Keymap(KeymapCmd::Apply {
            file,
            yes,
            timeout,
            no_wait,
            trial,
        }) => commands::keymap_apply(&mut ctx, file, yes, timeout, no_wait, trial),
        Cmd::Keymap(KeymapCmd::Set {
            layer,
            pos,
            keycode,
            yes,
            timeout,
            no_wait,
        }) => commands::keymap_set(&mut ctx, layer, pos, keycode, yes, timeout, no_wait),
        Cmd::Macro(MacroCmd::List) => macro_commands::list(&mut ctx),
        Cmd::Macro(MacroCmd::Show { id }) => macro_commands::show(&mut ctx, id),
        Cmd::Macro(MacroCmd::Export { id, output }) => macro_commands::export(&mut ctx, id, output),
        Cmd::Macro(MacroCmd::Diff { file }) => macro_commands::diff(&mut ctx, file),
        Cmd::Macro(MacroCmd::Apply {
            file,
            yes,
            timeout,
            no_wait,
        }) => macro_commands::apply(&mut ctx, file, yes, timeout, no_wait),
        Cmd::Macro(MacroCmd::Delete {
            id,
            yes,
            timeout,
            no_wait,
        }) => macro_commands::delete(&mut ctx, id, yes, timeout, no_wait),
        Cmd::Macro(MacroCmd::Test {
            id,
            yes,
            timeout,
            no_wait,
        }) => macro_commands::test(&mut ctx, id, yes, timeout, no_wait),
        Cmd::Undo { yes } => commands::undo_redo(&mut ctx, false, yes, None, false),
        Cmd::Redo {
            yes,
            timeout,
            no_wait,
        } => commands::undo_redo(&mut ctx, true, yes, timeout, no_wait),
        Cmd::History { limit } => commands::history(&mut ctx, limit),
        Cmd::Pending(PendingCmd::List) => commands::pending_list(&mut ctx),
        // 状態を出したうえで、状態に応じた終了コードを返す
        Cmd::Pending(PendingCmd::Status { id }) => match commands::pending_status(&mut ctx, id) {
            Ok(code) => return code,
            Err(e) => Err(e),
        },
    };
    match result {
        Ok(()) => exit::OK,
        Err(e) => {
            ctx.emit_error(&e);
            e.exit
        }
    }
}
