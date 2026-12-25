//! Windows 版のうち、OS を呼ばない部分（変換と判定）。Linux でもテストする（`cfg(any(windows, test))`）。

use std::path::Path;

/// クリップボードの形式の番号（`winuser.h` の `CF_*`）。
pub const CF_UNICODETEXT: u32 = 13;
pub const CF_HDROP: u32 = 15;
pub const CF_DIB: u32 = 8;
pub const CF_DIBV5: u32 = 17;

/// テキスト以外を退避したときの MIME タイプ（後ろに形式の番号を付ける）。
const RAW_MIME_PREFIX: &str = "application/x-win32-clipboard;format=";

/// 退避して元に戻せる形式を、優先する順に選ぶ。
///
/// 中身がただのメモリの塊（`HGLOBAL`）の形式だけを扱う。`CF_BITMAP` などは別の種類のハンドルで、
/// 同じ読み方をすると壊れる。ここに無い形式しか無ければ `None`（呼び出し側は何も書き換えずに失敗する）。
pub fn pick_format(available: impl Fn(u32) -> bool) -> Option<u32> {
    [CF_UNICODETEXT, CF_HDROP, CF_DIBV5, CF_DIB]
        .into_iter()
        .find(|&f| available(f))
}

pub fn raw_mime(format: u32) -> String {
    format!("{RAW_MIME_PREFIX}{format}")
}

/// [`raw_mime`] の逆。
pub fn raw_format(mime: &str) -> Option<u32> {
    mime.strip_prefix(RAW_MIME_PREFIX)?.parse().ok()
}

/// UTF-8 → `CF_UNICODETEXT` の中身（UTF-16LE・NUL 終端）のバイト列。
pub fn utf16_bytes(text: &str) -> Vec<u8> {
    text.encode_utf16()
        .chain([0])
        .flat_map(u16::to_le_bytes)
        .collect()
}

/// `CF_UNICODETEXT` の中身 → UTF-8。最初の NUL まで（確保されたメモリは中身より大きいことがある）。
pub fn utf8_from_utf16_bytes(bytes: &[u8]) -> String {
    // 2 バイトずつに区切る（`.0` は区切れた分。末尾の半端な 1 バイトは捨てる）
    let units = bytes
        .as_chunks::<2>()
        .0
        .iter()
        .map(|c| u16::from_le_bytes(*c))
        .take_while(|&u| u != 0);
    char::decode_utf16(units)
        .map(|r| r.unwrap_or(char::REPLACEMENT_CHARACTER))
        .collect()
}

/// 固定長の UTF-16 の欄（通知の本文など）に、入るだけ写す。必ず NUL で終わり、サロゲートペアは割らない。
pub fn copy_truncated<const N: usize>(text: &str) -> [u16; N] {
    let mut buf = [0u16; N];
    let mut len = 0;
    for c in text.chars() {
        let n = c.len_utf16();
        if len + n >= N {
            break;
        }
        c.encode_utf16(&mut buf[len..len + n]);
        len += n;
    }
    buf
}

/// `open_app` に渡してよい値か。Linux 版と同じく「名前だけ」か「絶対パス」に限る
/// （`ShellExecuteW` は URL や `shell:` も開けるので、ここで絞る）。
pub fn is_valid_app(app: &str) -> bool {
    if app.trim().is_empty() || app.contains('\0') {
        return false;
    }
    let b = app.as_bytes();
    let drive_path =
        b.len() > 3 && b[0].is_ascii_alphabetic() && b[1] == b':' && matches!(b[2], b'\\' | b'/');
    let unc_path = app.starts_with(r"\\");
    drive_path || unc_path || !app.contains(['\\', '/', ':'])
}

/// ローカル時刻を [`super::LocalTime`] の形にする。
pub fn format_local_time(year: u16, month: u16, day: u16, hour: u16, minute: u16) -> super::LocalTime {
    super::LocalTime {
        date: format!("{year:04}-{month:02}-{day:02}"),
        time: format!("{hour:02}:{minute:02}"),
    }
}

/// `-Command` に渡すスクリプト。
///
/// - 前置き: 入出力を UTF-8（BOM なし）にする。Windows PowerShell の既定は日本語環境だと CP932
/// - 後置き: 最後のコマンドが失敗したら、その終了コードで終わる（`sh -c` と同じ意味にする。
///   何もしないと PowerShell は外部コマンドの終了コードを 1 にまとめる）
pub fn powershell_script(line: &str) -> String {
    format!(
        "$ProgressPreference='SilentlyContinue'\n\
         [Console]::InputEncoding=[Console]::OutputEncoding=$OutputEncoding=New-Object System.Text.UTF8Encoding $false\n\
         {line}\n\
         if (-not $?) {{ if ($LASTEXITCODE) {{ exit $LASTEXITCODE }} else {{ exit 1 }} }}"
    )
}

/// 出力の先頭の UTF-8 BOM を落とす。
pub fn strip_bom(mut out: Vec<u8>) -> Vec<u8> {
    if out.starts_with(&[0xEF, 0xBB, 0xBF]) {
        out.drain(..3);
    }
    out
}

/// システム音のセッションの論理名と表示名。
pub const SYSTEM_SOUNDS_ID: &str = "system_sounds";
pub const SYSTEM_SOUNDS_NAME: &str = "システム音";

/// 実行ファイルのパスから `(binary, 名前)` を作る。`binary` は Linux の `application.process.binary` に当たる。
pub fn names_from_image(path: &str) -> Option<(String, String)> {
    // Linux のテストでも `\` 区切りを読めるように、自分で分ける
    let file = path.rsplit(['\\', '/']).next().filter(|f| !f.is_empty())?;
    let stem = Path::new(file).file_stem()?.to_str()?;
    Some((file.to_owned(), stem.to_owned()))
}

/// セッションの表示名として使えるか。空や、`@%SystemRoot%...` のようなリソースの参照は使わない。
pub fn usable_display_name(name: &str) -> Option<String> {
    let name = name.trim();
    (!name.is_empty() && !name.starts_with('@')).then(|| name.to_owned())
}

/// 音量（0.0〜1.0）→ %。
pub fn scalar_to_percent(scalar: f32) -> u32 {
    (scalar.clamp(0.0, 1.0) * 100.0).round() as u32
}

/// % → 音量（0.0〜1.0）。Core Audio のアプリ別音量は 100% が上限。
pub fn percent_to_scalar(percent: u32) -> f32 {
    percent.min(100) as f32 / 100.0
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn picks_a_restorable_clipboard_format() {
        assert_eq!(
            pick_format(|f| f == CF_DIB || f == CF_UNICODETEXT),
            Some(CF_UNICODETEXT)
        );
        assert_eq!(pick_format(|f| f == CF_HDROP), Some(CF_HDROP));
        // ビットマップのハンドル（CF_BITMAP=2）や独自形式だけなら退避できない
        assert_eq!(pick_format(|f| f == 2 || f == 0xC123), None);
        assert_eq!(raw_format(&raw_mime(CF_DIB)), Some(CF_DIB));
        assert_eq!(raw_format(super::super::Clipboard::TEXT_MIME), None);
    }

    #[test]
    fn utf16_round_trip() {
        let text = "日本語 𠮷 👍\r\nline";
        let mut bytes = utf16_bytes(text);
        assert_eq!(&bytes[bytes.len() - 2..], [0, 0]);
        bytes.extend([0x41, 0, 0x42]); // NUL より後ろと、半端な1バイトは無視する
        assert_eq!(utf8_from_utf16_bytes(&bytes), text);
    }

    #[test]
    fn truncates_without_splitting_surrogates() {
        assert_eq!(copy_truncated::<4>("abcdef"), [97, 98, 99, 0]);
        // 👍 は 2 単位なので、残り 1 単位には入れない
        assert_eq!(copy_truncated::<4>("ab👍"), [97, 98, 0, 0]);
        assert_eq!(copy_truncated::<2>(""), [0, 0]);
    }

    #[test]
    fn app_is_a_name_or_an_absolute_path() {
        for ok in [
            "notepad",
            "My App.exe",
            r"C:\Program Files\x\x.exe",
            r"\\host\share\a.exe",
        ] {
            assert!(is_valid_app(ok), "{ok}");
        }
        for bad in [
            "",
            "  ",
            "https://example.com",
            "shell:startup",
            r"..\a.exe",
            "a/b",
            "C:",
            "a\0b",
        ] {
            assert!(!is_valid_app(bad), "{bad:?}");
        }
    }

    #[test]
    fn local_time_and_bom_and_script() {
        let t = format_local_time(2026, 1, 2, 3, 4);
        assert_eq!((t.date.as_str(), t.time.as_str()), ("2026-01-02", "03:04"));
        assert_eq!(strip_bom(b"\xEF\xBB\xBFa".to_vec()), b"a");
        assert_eq!(strip_bom(b"a".to_vec()), b"a");
        let script = powershell_script("Write-Output \"a\" # コメント");
        // コメントがあっても後置きが消されないように、別の行に置く
        assert!(script.contains("\nWrite-Output \"a\" # コメント\nif (-not $?)"));
    }

    #[test]
    fn audio_names_and_volume() {
        assert_eq!(
            names_from_image(r"C:\Program Files\Mozilla Firefox\firefox.exe"),
            Some(("firefox.exe".into(), "firefox".into()))
        );
        assert_eq!(names_from_image(""), None);
        // システム音は、ほかのアプリと同じ規則でまとめられる論理名にする
        assert_eq!(SYSTEM_SOUNDS_ID, SYSTEM_SOUNDS_ID.to_lowercase());
        assert!(!SYSTEM_SOUNDS_NAME.is_empty());
        assert_eq!(usable_display_name("  Music "), Some("Music".into()));
        assert_eq!(
            usable_display_name(r"@%SystemRoot%\System32\AudioSrv.Dll,-202"),
            None
        );
        assert_eq!(scalar_to_percent(0.499_999), 50);
        assert_eq!(scalar_to_percent(2.0), 100);
        assert_eq!(percent_to_scalar(150), 1.0);
        assert_eq!(percent_to_scalar(25), 0.25);
    }
}
