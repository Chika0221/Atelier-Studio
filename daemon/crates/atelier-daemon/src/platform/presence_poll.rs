//! 「誰かが見ている間だけ」定期的に読み直して、差があれば知らせる（Windows の音量の監視に使う）。
//!
//! 仕様（§9）は待機のためのポーリングを禁じているので、接続が1つも無い間はタイマーも使わず、
//! 合図が来るまで寝る。OS を呼ばないので Linux でもテストする（`cfg(any(windows, test))`）。

use std::sync::mpsc::{Receiver, RecvTimeoutError};
use std::time::Duration;

/// 監視スレッドへの合図。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Signal {
    /// 接続があるか（変わったとき）。
    Watched(bool),
    Stop,
}

/// [`Signal::Stop`] が来るまで回る。`read` は今の状態、`on_change` は前に読んだものと違うときに呼ぶ。
pub fn run<T: PartialEq>(
    signals: &Receiver<Signal>,
    interval: Duration,
    mut read: impl FnMut() -> T,
    mut on_change: impl FnMut(),
) {
    // 起動時に1回だけ読んで、比べる元にする
    let mut last = read();
    let mut watched = false;
    loop {
        let signal = if watched {
            signals.recv_timeout(interval)
        } else {
            // 期限なしで待つ（定期的には起きない）
            signals.recv().map_err(|_| RecvTimeoutError::Disconnected)
        };
        match signal {
            // 再開したら、下ですぐに1回読み直す
            Ok(Signal::Watched(true)) => watched = true,
            Ok(Signal::Watched(false)) => {
                watched = false;
                continue;
            }
            Ok(Signal::Stop) | Err(RecvTimeoutError::Disconnected) => return,
            Err(RecvTimeoutError::Timeout) => {}
        }
        let now = read();
        if now != last {
            last = now;
            on_change();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Arc;
    use std::sync::atomic::{AtomicU32, Ordering};
    use std::sync::mpsc;
    use std::thread;

    #[test]
    fn reads_only_while_watched_and_reports_changes_on_resume() {
        let (tx, rx) = mpsc::channel();
        let (read_tx, reads) = mpsc::channel();
        let (changed_tx, changes) = mpsc::channel();
        let value = Arc::new(AtomicU32::new(1));
        let seen = value.clone();
        let thread = thread::spawn(move || {
            run(
                &rx,
                Duration::from_millis(5),
                move || {
                    let v = seen.load(Ordering::SeqCst);
                    let _ = read_tx.send(v);
                    v
                },
                move || {
                    let _ = changed_tx.send(());
                },
            )
        });
        let long = Duration::from_secs(5);
        let quiet = Duration::from_millis(100);

        // 起動時の1回だけで、接続が無い間は読まない
        assert_eq!(reads.recv_timeout(long), Ok(1));
        assert!(reads.recv_timeout(quiet).is_err());

        // 接続が来たら、止まっていた間の変化をすぐ知らせて、定期的に読み始める
        value.store(2, Ordering::SeqCst);
        tx.send(Signal::Watched(true)).unwrap();
        changes.recv_timeout(long).unwrap();
        for _ in 0..3 {
            assert_eq!(reads.recv_timeout(long), Ok(2));
        }
        assert!(changes.try_recv().is_err(), "変わっていないのに知らせた");

        // 切れたら止まる
        tx.send(Signal::Watched(false)).unwrap();
        while reads.recv_timeout(quiet).is_ok() {}
        value.store(3, Ordering::SeqCst);
        assert!(reads.recv_timeout(quiet).is_err());
        assert!(changes.try_recv().is_err());

        tx.send(Signal::Stop).unwrap();
        thread.join().unwrap();
    }
}
