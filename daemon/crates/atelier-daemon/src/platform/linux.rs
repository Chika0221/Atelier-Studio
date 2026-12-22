//! Linux（Wayland 想定）の実装。
//!
//! | 操作 | 方法 |
//! | --- | --- |
//! | キー送信 | `evdev` クレートで `/dev/uinput` に仮想キーボードを作って送る（udev ルールで権限が要る） |
//! | クリップボード | `wl-paste` / `wl-copy`（wl-clipboard） |
//! | 通知 | `notify-send` |
//! | アプリ起動 | デスクトップエントリ（`<app>.desktop`）があれば `gio launch`、無ければ PATH の実行ファイル |
//! | コマンド | `sh -c` / `sh <script>`（[`super::process`]） |
//! | URL を開く | `xdg-open`（引数で渡す） |
//! | メディア・音量 | 同じ仮想キーボードでメディアキーを送る（OS のショートカット・音量表示がそのまま効く） |
//! | ローカル時刻 | `date`（std にはタイムゾーンを扱う手段が無いため） |
//!
//! 外部コマンドには引数を配列で渡し、シェル文字列に埋め込まない。stderr は捨てる（ログに中身を出さない）。

use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::Duration;

use atelier_core::macros::MediaCommand;
use evdev::uinput::VirtualDevice;
use evdev::{AttributeSet, EventType, InputEvent, KeyCode};

use super::{
    Clipboard, CommandKind, CommandOutput, CommandSpec, LocalTime, PlatformAdapter, PlatformError, process,
};

/// 補助コマンド（wl-copy など）のタイムアウト。
const HELPER_TIMEOUT: Duration = Duration::from_secs(5);
/// 仮想キーボードを作った直後、コンポジタが認識するまで待つ時間。
const DEVICE_SETTLE: Duration = Duration::from_millis(300);
/// キーを1つ押す・離すごとの間隔。
const KEY_GAP: Duration = Duration::from_millis(8);

#[derive(Default)]
pub struct LinuxPlatform {
    /// 仮想キーボード。最初のキー送信のときに作り、デーモンが終わるまで持つ。
    keyboard: Option<VirtualDevice>,
}

impl LinuxPlatform {
    fn keyboard(&mut self) -> Result<&mut VirtualDevice, PlatformError> {
        if self.keyboard.is_none() {
            let dev = create_keyboard()?;
            self.keyboard = Some(dev);
            std::thread::sleep(DEVICE_SETTLE);
        }
        Ok(self.keyboard.as_mut().expect("作ったばかり"))
    }

    /// Linux のキーコードを順に押し、逆順に離す。
    fn emit_chord(&mut self, codes: &[u16]) -> Result<(), PlatformError> {
        let dev = self.keyboard()?;
        let mut result = Ok(());
        let mut pressed = Vec::new();
        for &c in codes {
            if let Err(e) = dev.emit(&[key_event(c, true)]) {
                result = Err(uinput_error(&e));
                break;
            }
            pressed.push(c);
            std::thread::sleep(KEY_GAP);
        }
        // 途中で失敗しても、押したキーは必ず離す（押しっぱなしを残さない）
        for &c in pressed.iter().rev() {
            if let Err(e) = dev.emit(&[key_event(c, false)])
                && result.is_ok()
            {
                result = Err(uinput_error(&e));
            }
            std::thread::sleep(KEY_GAP);
        }
        result
    }
}

/// メディア・音量キーの Linux のキーコード。
fn media_evdev(command: MediaCommand) -> u16 {
    match command {
        MediaCommand::PlayPause => KeyCode::KEY_PLAYPAUSE,
        MediaCommand::Next => KeyCode::KEY_NEXTSONG,
        MediaCommand::Previous => KeyCode::KEY_PREVIOUSSONG,
        MediaCommand::VolumeUp => KeyCode::KEY_VOLUMEUP,
        MediaCommand::VolumeDown => KeyCode::KEY_VOLUMEDOWN,
        MediaCommand::Mute => KeyCode::KEY_MUTE,
    }
    .code()
}

/// 仮想キーボードが送れるキー。ここに無いキーは送っても無視される。
fn keyboard_keys() -> AttributeSet<KeyCode> {
    let mut keys = AttributeSet::<KeyCode>::new();
    for (usage, _) in atelier_core::macros::KEY_NAMES {
        if let Some(code) = usage_to_evdev(*usage) {
            keys.insert(KeyCode::new(code));
        }
    }
    for command in MediaCommand::ALL {
        keys.insert(KeyCode::new(media_evdev(command)));
    }
    keys
}

/// `xdg-open <url>`。URL は引数1個として渡す（シェルを通さない）。
fn url_command(url: &str) -> Command {
    let mut cmd = Command::new("xdg-open");
    cmd.arg(url);
    cmd
}

fn uinput_error(e: &std::io::Error) -> PlatformError {
    match e.kind() {
        std::io::ErrorKind::PermissionDenied => PlatformError::PermissionDenied(
            "/dev/uinput に書けません。udev ルールを確認してください（docs/linux-setup.md）".into(),
        ),
        std::io::ErrorKind::NotFound => PlatformError::NotFound(
            "/dev/uinput がありません（uinput カーネルモジュールを読み込んでください）".into(),
        ),
        _ => PlatformError::Failed(format!("仮想キーボードを作れません: {e}")),
    }
}

fn create_keyboard() -> Result<VirtualDevice, PlatformError> {
    let keys = keyboard_keys();
    VirtualDevice::builder()
        .and_then(|b| b.name("Atelier Macro Keyboard").with_keys(&keys))
        .and_then(|b| b.build())
        .map_err(|e| uinput_error(&e))
}

/// USB HID usage（キーボードページ）→ Linux のキーコード。
///
/// 根拠は Linux カーネル `drivers/hid/hid-input.c` の `hid_keyboard[]`。
/// [`atelier_core::macros::KEY_NAMES`] に載せた usage だけを扱う。
pub fn usage_to_evdev(usage: u8) -> Option<u16> {
    // 0x04〜0x73 は表で引く（hid_keyboard[] の該当部分をそのまま写した）
    const TABLE: [u16; 0x74] = [
        0, 0, 0, 0, 30, 48, 46, 32, 18, 33, 34, 35, 23, 36, 37, 38, // 0x00
        50, 49, 24, 25, 16, 19, 31, 20, 22, 47, 17, 45, 21, 44, 2, 3, // 0x10
        4, 5, 6, 7, 8, 9, 10, 11, 28, 1, 14, 15, 57, 12, 13, 26, // 0x20
        27, 43, 43, 39, 40, 41, 51, 52, 53, 58, 59, 60, 61, 62, 63, 64, // 0x30
        65, 66, 67, 68, 87, 88, 99, 70, 119, 110, 102, 104, 111, 107, 109, 106, // 0x40
        105, 108, 103, 69, 98, 55, 74, 78, 96, 79, 80, 81, 75, 76, 77, 71, // 0x50
        72, 73, 82, 83, 86, 127, 116, 117, 183, 184, 185, 186, 187, 188, 189, 190, // 0x60
        191, 192, 193, 194, // 0x70
    ];
    let code = match usage {
        0x04..=0x73 => TABLE[usage as usize],
        0x85 => 121, // KEY_KPCOMMA
        0x87 => 89,  // KEY_RO
        0x88 => 93,  // KEY_KATAKANAHIRAGANA
        0x89 => 124, // KEY_YEN
        0x8A => 92,  // KEY_HENKAN
        0x8B => 94,  // KEY_MUHENKAN
        0x90 => 122, // KEY_HANGEUL（かな）
        0x91 => 123, // KEY_HANJA（英数）
        0xE0 => 29,  // KEY_LEFTCTRL
        0xE1 => 42,  // KEY_LEFTSHIFT
        0xE2 => 56,  // KEY_LEFTALT
        0xE3 => 125, // KEY_LEFTMETA
        0xE4 => 97,  // KEY_RIGHTCTRL
        0xE5 => 54,  // KEY_RIGHTSHIFT
        0xE6 => 100, // KEY_RIGHTALT
        0xE7 => 126, // KEY_RIGHTMETA
        _ => 0,
    };
    (code != 0).then_some(code)
}

fn key_event(code: u16, down: bool) -> InputEvent {
    InputEvent::new(EventType::KEY.0, code, i32::from(down))
}

/// 補助コマンドを動かして、終了コード 0 を確かめる。
fn helper(
    cmd: Command,
    program: &str,
    stdin: Option<&[u8]>,
    capture: bool,
) -> Result<CommandOutput, PlatformError> {
    let out = process::run(cmd, program, stdin, capture, HELPER_TIMEOUT)?;
    Ok(out)
}

fn ensure_ok(out: &CommandOutput, program: &str) -> Result<(), PlatformError> {
    match out.code {
        Some(0) => Ok(()),
        Some(c) => Err(PlatformError::Failed(format!(
            "{program} が終了コード {c} で失敗しました"
        ))),
        None => Err(PlatformError::Failed(format!(
            "{program} がシグナルで終了しました"
        ))),
    }
}

/// クリップボードの種類から、取っておく1種類を選ぶ（テキストを優先）。
fn pick_mime(types: &str) -> Option<String> {
    let list: Vec<&str> = types.lines().map(str::trim).filter(|l| !l.is_empty()).collect();
    const PREFER: [&str; 4] = ["text/plain;charset=utf-8", "UTF8_STRING", "text/plain", "STRING"];
    PREFER
        .iter()
        .find(|p| list.contains(p))
        .map(|p| p.to_string())
        .or_else(|| list.first().map(|s| s.to_string()))
}

/// `<app>.desktop` を XDG のデータディレクトリから探す。
fn find_desktop_entry(app: &str) -> Option<PathBuf> {
    let id = app.strip_suffix(".desktop").unwrap_or(app);
    if id.is_empty() || id.contains('/') {
        return None;
    }
    let mut dirs: Vec<PathBuf> = Vec::new();
    match std::env::var_os("XDG_DATA_HOME").filter(|v| !v.is_empty()) {
        Some(d) => dirs.push(PathBuf::from(d)),
        None => {
            if let Some(home) = dirs::home_dir() {
                dirs.push(home.join(".local/share"));
            }
        }
    }
    let data_dirs = std::env::var("XDG_DATA_DIRS")
        .ok()
        .filter(|v| !v.is_empty())
        .unwrap_or_else(|| "/usr/local/share:/usr/share".into());
    dirs.extend(data_dirs.split(':').filter(|d| !d.is_empty()).map(PathBuf::from));
    dirs.into_iter()
        .map(|d| d.join("applications").join(format!("{id}.desktop")))
        .find(|p| p.is_file())
}

/// PATH から実行ファイルを探す（`/` を含むなら絶対パスとして扱う）。
fn find_executable(app: &str) -> Option<PathBuf> {
    use std::os::unix::fs::PermissionsExt;
    let is_exec = |p: &Path| {
        p.is_file()
            && std::fs::metadata(p)
                .map(|m| m.permissions().mode() & 0o111 != 0)
                .unwrap_or(false)
    };
    if app.contains('/') {
        let p = PathBuf::from(app);
        return (p.is_absolute() && is_exec(&p)).then_some(p);
    }
    let path = std::env::var_os("PATH")?;
    std::env::split_paths(&path)
        .map(|d| d.join(app))
        .find(|p| is_exec(p))
}

impl PlatformAdapter for LinuxPlatform {
    fn send_chord(&mut self, usages: &[u8]) -> Result<(), PlatformError> {
        let codes = usages
            .iter()
            .map(|u| {
                usage_to_evdev(*u)
                    .ok_or_else(|| PlatformError::Failed(format!("送れないキーです（usage 0x{u:02X}）")))
            })
            .collect::<Result<Vec<_>, _>>()?;
        self.emit_chord(&codes)
    }

    fn read_clipboard(&mut self) -> Result<Option<Clipboard>, PlatformError> {
        let mut list = Command::new("wl-paste");
        list.arg("--list-types");
        let types = helper(list, "wl-paste", None, true)?;
        // 空のクリップボードでは終了コード ≠ 0（"Nothing is copied"）になる
        if types.code != Some(0) {
            return Ok(None);
        }
        let Some(mime) = pick_mime(&String::from_utf8_lossy(&types.stdout)) else {
            return Ok(None);
        };
        let mut get = Command::new("wl-paste");
        get.args(["--no-newline", "--type", &mime]);
        let out = helper(get, "wl-paste", None, true)?;
        ensure_ok(&out, "wl-paste")?;
        Ok(Some(Clipboard {
            mime,
            data: out.stdout,
        }))
    }

    fn write_clipboard(&mut self, content: Option<&Clipboard>) -> Result<(), PlatformError> {
        // wl-copy は裏で常駐する子を fork する。stdout をパイプにするとその子が握って待ち続けるので、
        // 受け取らない（process::run は capture=false なら /dev/null につなぐ）
        let mut cmd = Command::new("wl-copy");
        let out = match content {
            Some(c) => {
                cmd.args(["--type", &c.mime]);
                helper(cmd, "wl-copy", Some(&c.data), false)?
            }
            None => {
                cmd.arg("--clear");
                helper(cmd, "wl-copy", None, false)?
            }
        };
        ensure_ok(&out, "wl-copy")
    }

    fn open_app(&mut self, app: &str) -> Result<(), PlatformError> {
        if let Some(entry) = find_desktop_entry(app) {
            let mut cmd = Command::new("gio");
            cmd.arg("launch").arg(&entry);
            let out = process::run(cmd, "gio", None, false, Duration::from_secs(10))?;
            return ensure_ok(&out, "gio launch");
        }
        let Some(exe) = find_executable(app) else {
            return Err(PlatformError::NotFound(format!(
                "アプリ {app} が見つかりません（{app}.desktop も PATH の実行ファイルもありません）"
            )));
        };
        process::spawn_detached(Command::new(exe), app)
    }

    fn open_url(&mut self, url: &str) -> Result<(), PlatformError> {
        process::spawn_detached(url_command(url), "xdg-open")
    }

    fn media_key(&mut self, command: MediaCommand) -> Result<(), PlatformError> {
        self.emit_chord(&[media_evdev(command)])
    }

    fn local_time(&mut self) -> Result<LocalTime, PlatformError> {
        let mut cmd = Command::new("date");
        cmd.arg("+%Y-%m-%d %H:%M");
        let out = helper(cmd, "date", None, true)?;
        ensure_ok(&out, "date")?;
        LocalTime::parse(&String::from_utf8_lossy(&out.stdout))
            .ok_or_else(|| PlatformError::Failed("date の出力を読めません".into()))
    }

    fn run(&mut self, spec: &CommandSpec) -> Result<CommandOutput, PlatformError> {
        let mut cmd = Command::new("sh");
        match &spec.kind {
            CommandKind::Shell(line) => {
                cmd.arg("-c").arg(line);
            }
            CommandKind::Script(path) => {
                cmd.arg(path);
            }
        }
        if let Some(dir) = &spec.cwd {
            cmd.current_dir(dir);
        }
        cmd.envs(spec.env.iter().map(|(k, v)| (k.as_str(), v.as_str())));
        process::run(
            cmd,
            "sh",
            spec.stdin.as_deref(),
            spec.capture_stdout,
            spec.timeout,
        )
    }

    fn notify(&mut self, title: &str, text: &str) -> Result<(), PlatformError> {
        let mut cmd = Command::new("notify-send");
        // `--` の後ろは位置引数（`-` で始まる文言をオプションと取り違えない）
        cmd.args(["--app-name=Atelier", "--", title, text]);
        let out = helper(cmd, "notify-send", None, false)?;
        ensure_ok(&out, "notify-send")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn evdev_table_matches_kernel_constants() {
        let check = [
            (0x04, KeyCode::KEY_A),
            (0x06, KeyCode::KEY_C),
            (0x19, KeyCode::KEY_V),
            (0x1D, KeyCode::KEY_Z),
            (0x1E, KeyCode::KEY_1),
            (0x27, KeyCode::KEY_0),
            (0x28, KeyCode::KEY_ENTER),
            (0x29, KeyCode::KEY_ESC),
            (0x2C, KeyCode::KEY_SPACE),
            (0x38, KeyCode::KEY_SLASH),
            (0x39, KeyCode::KEY_CAPSLOCK),
            (0x3A, KeyCode::KEY_F1),
            (0x45, KeyCode::KEY_F12),
            (0x46, KeyCode::KEY_SYSRQ),
            (0x4C, KeyCode::KEY_DELETE),
            (0x4F, KeyCode::KEY_RIGHT),
            (0x52, KeyCode::KEY_UP),
            (0x58, KeyCode::KEY_KPENTER),
            (0x62, KeyCode::KEY_KP0),
            (0x65, KeyCode::KEY_COMPOSE),
            (0x68, KeyCode::KEY_F13),
            (0x73, KeyCode::KEY_F24),
            (0x89, KeyCode::KEY_YEN),
            (0xE0, KeyCode::KEY_LEFTCTRL),
            (0xE3, KeyCode::KEY_LEFTMETA),
            (0xE7, KeyCode::KEY_RIGHTMETA),
        ];
        for (usage, key) in check {
            assert_eq!(usage_to_evdev(usage), Some(key.code()), "usage 0x{usage:02X}");
        }
        // 名前の表に載せた usage は全部送れる
        for (usage, names) in atelier_core::macros::KEY_NAMES {
            assert!(usage_to_evdev(*usage).is_some(), "{names:?}");
        }
    }

    #[test]
    fn media_keys_are_declared_on_the_virtual_keyboard() {
        let expect = [
            (MediaCommand::PlayPause, KeyCode::KEY_PLAYPAUSE),
            (MediaCommand::Next, KeyCode::KEY_NEXTSONG),
            (MediaCommand::Previous, KeyCode::KEY_PREVIOUSSONG),
            (MediaCommand::VolumeUp, KeyCode::KEY_VOLUMEUP),
            (MediaCommand::VolumeDown, KeyCode::KEY_VOLUMEDOWN),
            (MediaCommand::Mute, KeyCode::KEY_MUTE),
        ];
        let keys = keyboard_keys();
        for (command, key) in expect {
            assert_eq!(media_evdev(command), key.code());
            assert!(keys.contains(key), "{command:?}");
        }
    }

    #[test]
    fn url_is_a_single_argument_of_xdg_open() {
        let url = "https://example.com/?a=1&b=$(x);y";
        let cmd = url_command(url);
        assert_eq!(cmd.get_program(), "xdg-open");
        assert_eq!(cmd.get_args().collect::<Vec<_>>(), [url]);
    }

    #[test]
    fn local_time_is_read_from_date() {
        let t = LinuxPlatform::default().local_time().unwrap();
        assert_eq!((t.date.len(), t.time.len()), (10, 5));
        assert_eq!(LocalTime::parse("garbage"), None);
        assert_eq!(LocalTime::parse("2026-01-02 03:0x"), None);
    }

    #[test]
    fn picks_text_mime_first() {
        assert_eq!(
            pick_mime("image/png\ntext/plain\nUTF8_STRING\n").as_deref(),
            Some("UTF8_STRING")
        );
        assert_eq!(pick_mime("image/png\n").as_deref(), Some("image/png"));
        assert_eq!(pick_mime(""), None);
    }

    #[test]
    fn script_and_env_are_passed_without_shell_interpolation() {
        // 本物の sh で、環境変数として渡った値がそのまま届くこと（`$(...)` などが展開されない）
        let dir = std::env::temp_dir().join(format!("atelier-linux-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(
            dir.join("run.sh"),
            "printf '%s|%s' \"$ATELIER_ARG_SCENE\" \"$(pwd)\"",
        )
        .unwrap();
        let mut p = LinuxPlatform::default();
        let out = p
            .run(&CommandSpec {
                kind: CommandKind::Script(dir.join("run.sh")),
                cwd: Some(dir.clone()),
                env: vec![("ATELIER_ARG_SCENE".into(), "$(touch pwned) 作業中".into())],
                stdin: None,
                capture_stdout: true,
                timeout: Duration::from_secs(5),
            })
            .unwrap();
        let canon = dir.canonicalize().unwrap();
        assert_eq!(
            String::from_utf8(out.stdout).unwrap(),
            format!("$(touch pwned) 作業中|{}", canon.display())
        );
        assert!(!dir.join("pwned").exists());
        let _ = std::fs::remove_dir_all(&dir);
    }
}
