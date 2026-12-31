//! 画面の下中央に短いポップアップを出す。デーモンが起動する（[`atelier_core::popup`]）。
//!
//! 標準入力から表示内容を JSON 1行ずつ読む。表示中に次の行が来たら中身を差し替えて時間を延ばし、
//! 最後の行から約 3 秒（取り外しは約 2.5 秒）で終了する（常駐しない）。
//! 接続は配列図と波、取り外しはアイコンと1行の小さい形で出す。GTK4 と layer-shell を使うので Linux だけ。

#[cfg(target_os = "linux")]
mod content;
#[cfg(target_os = "linux")]
mod draw;
#[cfg(target_os = "linux")]
mod motion;
#[cfg(target_os = "linux")]
mod window;

#[cfg(target_os = "linux")]
fn main() -> std::process::ExitCode {
    window::run()
}

#[cfg(not(target_os = "linux"))]
fn main() -> std::process::ExitCode {
    eprintln!("atelier-popup はこの OS では未対応です");
    std::process::ExitCode::FAILURE
}
