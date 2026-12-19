//! `atelier` の入口。引数・環境を読んで [`atelier_cli::run`] に渡し、終了コードで終わる。

use std::io::{BufReader, stderr, stdin, stdout};

fn main() {
    let code = atelier_cli::run(
        std::env::args_os(),
        atelier_cli::Env::from_process(),
        &mut stdout().lock(),
        &mut stderr().lock(),
        &mut BufReader::new(stdin().lock()),
    );
    std::process::exit(code);
}
