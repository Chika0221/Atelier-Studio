//! 履歴の計算（1本の線・現在地・50 件・goto・外部変更）とファイルの保存・読み込み。HID は使わない。

use super::*;
use crate::macros::tests::TempDir;
use atelier_ipc::message::HistoryTarget;

/// 1 レイヤー × 1 行 × 3 列の状態。
fn st(codes: [u16; 3]) -> KeymapState {
    KeymapState {
        layers: 1,
        rows: 1,
        cols: 3,
        keymap: vec![vec![codes.to_vec()]],
    }
}

fn at() -> String {
    "2026-12-19T00:00:00Z".into()
}

const A: [u16; 3] = [4, 5, 6];
const B: [u16; 3] = [41, 5, 6];
const C: [u16; 3] = [41, 7, 6];
const D: [u16; 3] = [41, 7, 8];

/// A → B → C の2件（現在地は C）。
fn abc() -> KeyboardHistory {
    let mut h = KeyboardHistory::new();
    h.push(HistorySource::Gui, st(A), st(B), at());
    h.push(HistorySource::Gui, st(B), st(C), at());
    h
}

fn ids(h: &KeyboardHistory) -> Vec<u64> {
    h.entries.iter().map(|e| e.id).collect()
}

#[test]
fn push_records_and_moves_cursor() {
    let h = abc();
    assert_eq!(ids(&h), [1, 2]);
    assert_eq!(h.cursor, 2);
    assert_eq!(h.current(), Some(&st(C)));
    assert_eq!(h.state_at(0), Some(&st(A)));
    assert_eq!(h.state_at(1), Some(&st(B)));
    assert_eq!(h.state_at(3), None);
    let e = h.entry(1).unwrap();
    assert_eq!(e.summary, "L0 R0C0: 0x0004 → 0x0029");
    assert_eq!(e.change.target(), HistoryTarget::Keymap);
    assert_eq!(e.approval, None);
}

#[test]
fn keeps_only_the_latest_50() {
    let mut h = KeyboardHistory::new();
    for i in 0..55u16 {
        h.push(HistorySource::Gui, st([i, 0, 0]), st([i + 1, 0, 0]), at());
    }
    assert_eq!(h.entries.len(), MAX_ENTRIES);
    assert_eq!(h.entries.first().unwrap().id, 6, "古い順に捨てる");
    assert_eq!(h.cursor, 55);
    assert_eq!(h.next_id, 56);
    // 一番古い位置は残った最古の項目の before
    assert_eq!(h.state_at(0), Some(&st([5, 0, 0])));
}

#[test]
fn new_change_after_undo_drops_the_redo_side() {
    let mut h = abc();
    h.cursor = 1; // Undo 1回ぶん（GUI が goto で適用した後）
    assert_eq!(h.next_position(), Some(2));
    h.push(HistorySource::Gui, st(B), st(D), at());
    assert_eq!(ids(&h), [1, 3], "Redo 側（2）は捨てた。id は再利用しない");
    assert_eq!(h.cursor, 3);
    assert_eq!(h.next_position(), None);

    // 一番前（0）から足すと全部捨てる
    h.cursor = 0;
    h.push(HistorySource::Gui, st(A), st(C), at());
    assert_eq!(ids(&h), [4]);
}

#[test]
fn prev_and_next_positions() {
    let mut h = abc();
    assert_eq!((h.prev_position(), h.next_position()), (Some(1), None));
    h.cursor = 1;
    assert_eq!((h.prev_position(), h.next_position()), (Some(0), Some(2)));
    h.cursor = 0;
    assert_eq!((h.prev_position(), h.next_position()), (None, Some(1)));
    let empty = KeyboardHistory::new();
    assert_eq!((empty.prev_position(), empty.next_position()), (None, None));
    assert!(!empty.has_position(0));
    assert!(h.has_position(0) && h.has_position(2) && !h.has_position(9));
}

#[test]
fn reconcile_records_external_change() {
    let mut empty = KeyboardHistory::new();
    assert_eq!(
        empty.reconcile(&st(A), at),
        Reconciled::Same,
        "空なら基準が無いので足さない"
    );
    assert!(empty.entries.is_empty());

    let mut h = abc();
    assert_eq!(h.reconcile(&st(C), at), Reconciled::Same);
    let Reconciled::Recorded(s) = h.reconcile(&st(D), at) else {
        panic!("外部変更として記録するはず");
    };
    assert_eq!(s.source, HistorySource::External);
    assert_eq!(s.summary, "外部変更 L0 R0C2: 0x0006 → 0x0008");
    assert_eq!(h.cursor, 3);
    let e = h.entry(3).unwrap();
    assert_eq!((e.before(), e.after()), (&st(C), &st(D)));

    // Undo の後に外で変わったら、Redo 側は捨てる（1本の線）
    let mut h = abc();
    h.cursor = 1;
    assert!(matches!(h.reconcile(&st(D), at), Reconciled::Recorded(_)));
    assert_eq!(ids(&h), [1, 3]);
}

#[test]
fn reconcile_resets_when_the_shape_changes() {
    let mut h = abc();
    let other = KeymapState {
        layers: 2,
        rows: 1,
        cols: 3,
        keymap: vec![vec![A.to_vec()], vec![A.to_vec()]],
    };
    assert_eq!(h.reconcile(&other, at), Reconciled::Reset);
    assert!(h.entries.is_empty());
    assert_eq!(h.cursor, 0);
    h.push(HistorySource::Gui, other.clone(), other.clone(), at());
    assert_eq!(h.entries[0].id, 3, "id は振り直さない");
}

#[test]
fn summary_text() {
    let d = |layer, col| KeyDiff {
        layer,
        row: 1,
        col,
        before: 9,
        after: 0xF0,
    };
    assert_eq!(
        summarize(HistorySource::Gui, &[d(2, 4)]),
        "L2 R1C4: 0x0009 → 0x00F0"
    );
    assert_eq!(
        summarize(HistorySource::Gui, &[d(0, 1), d(0, 2), d(2, 0)]),
        "3 キー（L0, L2）"
    );
    assert_eq!(
        summarize(HistorySource::External, &[d(0, 1), d(0, 2)]),
        "外部変更 2 キー（L0）"
    );
}

#[test]
fn rfc3339() {
    assert_eq!(rfc3339_utc(0), "1970-01-01T00:00:00Z");
    assert_eq!(rfc3339_utc(951_782_400), "2000-02-29T00:00:00Z");
    assert_eq!(rfc3339_utc(1_766_145_852), "2025-12-19T12:04:12Z");
}

// ---------------------------------------------------------------------------
// HistoryService（UID ごと・ファイル）
// ---------------------------------------------------------------------------

const UID: &str = "1122334455667788";
const UID2: &str = "aaaaaaaaaaaaaaaa";

#[test]
fn record_write_goto_keeps_the_redo_side() {
    let tmp = TempDir::new("history-goto");
    let mut svc = HistoryService::load(tmp.path().to_path_buf());
    assert!(svc.record_write(UID, HistorySource::Gui, st(A), st(B), None));
    assert!(svc.record_write(UID, HistorySource::Gui, st(B), st(C), None));

    // 1 の位置（B）を開いて適用した → 足さずに現在地を動かす
    assert!(svc.record_write(UID, HistorySource::Gui, st(C), st(B), Some(1)));
    let h = svc.keyboard(UID);
    assert_eq!(ids(&h), [1, 2], "Redo 側（2）は残す");
    assert_eq!(h.cursor, 1);

    // goto の印があっても、結果がその位置と違えば新しい1件（Redo 側は捨てる）
    assert!(svc.record_write(UID, HistorySource::Gui, st(B), st(D), Some(2)));
    let h = svc.keyboard(UID);
    assert_eq!(ids(&h), [1, 3]);
    assert_eq!(h.cursor, 3);

    // 何も変わっていなければ何もしない
    assert!(!svc.record_write(UID, HistorySource::Gui, st(D), st(D), None));
}

#[test]
fn record_write_records_external_change_first() {
    let tmp = TempDir::new("history-ext");
    let mut svc = HistoryService::load(tmp.path().to_path_buf());
    svc.record_write(UID, HistorySource::Gui, st(A), st(B), None);
    // 実機は Vial で C になっていて、そこから D に書いた
    svc.record_write(UID, HistorySource::Gui, st(C), st(D), None);
    let list = svc.list(UID);
    let sources: Vec<HistorySource> = list.entries.iter().map(|e| e.source).collect();
    assert_eq!(
        sources,
        [HistorySource::Gui, HistorySource::External, HistorySource::Gui]
    );
    assert_eq!(list.cursor, 3);
}

#[test]
fn histories_are_separated_by_uid() {
    let tmp = TempDir::new("history-uid");
    let mut svc = HistoryService::load(tmp.path().to_path_buf());
    svc.record_write(UID, HistorySource::Gui, st(A), st(B), None);
    svc.record_write(UID2, HistorySource::Gui, st(C), st(D), None);
    assert_eq!(svc.list(UID).entries.len(), 1);
    assert_eq!(svc.list(UID2).entries[0].changes[0].after, 8);
    assert_eq!(svc.list("ffffffffffffffff").entries.len(), 0);
    assert_eq!(svc.list("ffffffffffffffff").cursor, 0);
    // 別の UID の id は引けない
    assert_eq!(svc.get(UID2, 1).unwrap().id, 1);
    assert_eq!(
        svc.get("ffffffffffffffff", 1).unwrap_err().code,
        ErrorCode::NotFound
    );
}

#[test]
fn saves_and_loads_the_file() {
    let tmp = TempDir::new("history-file");
    let mut svc = HistoryService::load(tmp.path().to_path_buf());
    svc.record_write(UID, HistorySource::Gui, st(A), st(B), None);
    svc.record_write(UID, HistorySource::Gui, st(B), st(C), None);
    svc.record_write(UID, HistorySource::Gui, st(C), st(B), Some(1));

    let path = tmp.path().join("history.json");
    let v: serde_json::Value = serde_json::from_slice(&std::fs::read(&path).unwrap()).unwrap();
    assert_eq!(v["format"], 1);
    assert_eq!(v["keyboards"][UID]["cursor"], 1);
    assert_eq!(v["keyboards"][UID]["entries"][0]["target"], "keymap");
    assert_eq!(
        v["keyboards"][UID]["entries"][0]["before"]["keymap"],
        serde_json::json!([[[4, 5, 6]]])
    );
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let mode = std::fs::metadata(&path).unwrap().permissions().mode() & 0o777;
        assert_eq!(mode, 0o600, "本人だけが読める");
    }

    let again = HistoryService::load(tmp.path().to_path_buf());
    assert_eq!(again.keyboard(UID), svc.keyboard(UID));
}

#[test]
fn broken_or_unknown_files_are_set_aside() {
    let tmp = TempDir::new("history-broken");
    let path = tmp.path().join("history.json");
    std::fs::write(&path, b"{broken").unwrap();
    let mut svc = HistoryService::load(tmp.path().to_path_buf());
    assert!(svc.list(UID).entries.is_empty());
    let aside = tmp.path().join("history.json.broken");
    assert_eq!(std::fs::read(&aside).unwrap(), b"{broken", "中身はそのまま退避");
    assert!(!path.exists());
    // 次の保存は新しいファイルに書く（退避したものは上書きしない）
    svc.record_write(UID, HistorySource::Gui, st(A), st(B), None);
    assert!(path.exists());
    assert_eq!(std::fs::read(&aside).unwrap(), b"{broken");

    // 新しいデーモンの形式（format 2）も読まずに退避する
    std::fs::write(&path, br#"{"format":2,"keyboards":{}}"#).unwrap();
    let svc = HistoryService::load(tmp.path().to_path_buf());
    assert!(svc.list(UID).entries.is_empty());
    assert!(std::fs::read_to_string(&aside).unwrap().contains("\"format\":2"));
}

#[test]
fn plan_move_returns_states_without_moving_the_cursor() {
    let tmp = TempDir::new("history-move");
    let mut svc = HistoryService::load(tmp.path().to_path_buf());
    svc.record_write(UID, HistorySource::Gui, st(A), st(B), None);
    svc.record_write(UID, HistorySource::Gui, st(B), st(C), None);

    let (r, changed) = svc.plan_move(UID, &st(C), Move::Undo);
    let r = r.unwrap();
    assert!(!changed);
    assert_eq!((r.cursor, &r.keymap), (1, &st(B)));
    assert_eq!(r.entry.unwrap().id, 2, "戻す項目");
    assert_eq!(r.external, None);
    assert_eq!(svc.cursor(UID), 2, "書かないので現在地は動かない");

    let (r, _) = svc.plan_move(UID, &st(C), Move::Goto(0));
    let r = r.unwrap();
    assert_eq!((r.cursor, &r.keymap, r.entry), (0, &st(A), None));

    let (r, _) = svc.plan_move(UID, &st(C), Move::Redo);
    assert_eq!(r.unwrap_err().code, ErrorCode::NotFound);
    let (r, _) = svc.plan_move(UID, &st(C), Move::Goto(9));
    assert_eq!(r.unwrap_err().code, ErrorCode::NotFound);

    // Undo を適用した後（現在地 1）なら Redo できる
    svc.record_write(UID, HistorySource::Gui, st(C), st(B), Some(1));
    let (r, _) = svc.plan_move(UID, &st(B), Move::Redo);
    let r = r.unwrap();
    assert_eq!((r.cursor, &r.keymap), (2, &st(C)));
    assert_eq!(r.entry.unwrap().id, 2);

    // 空の履歴では Undo できない
    let (r, changed) = svc.plan_move(UID2, &st(A), Move::Undo);
    assert_eq!(r.unwrap_err().code, ErrorCode::NotFound);
    assert!(!changed);
}

#[test]
fn plan_move_records_external_change_first() {
    let tmp = TempDir::new("history-move-ext");
    let mut svc = HistoryService::load(tmp.path().to_path_buf());
    svc.record_write(UID, HistorySource::Gui, st(A), st(B), None);

    // 実機は Vial で D になっていた → 外部変更を足し、その Undo（= B へ戻す）を返す
    let (r, changed) = svc.plan_move(UID, &st(D), Move::Undo);
    let r = r.unwrap();
    assert!(changed);
    let ext = r.external.unwrap();
    assert_eq!((ext.id, ext.source), (2, HistorySource::External));
    assert_eq!((r.cursor, &r.keymap), (1, &st(B)));
    assert_eq!(r.entry.unwrap().id, 2);
    assert_eq!(svc.cursor(UID), 2);

    // 外で変わった後の Redo は、Redo 側が捨てられているので not_found（記録は残る）
    svc.record_write(UID, HistorySource::Gui, st(D), st(B), Some(1));
    let (r, changed) = svc.plan_move(UID, &st(A), Move::Redo);
    assert_eq!(r.unwrap_err().code, ErrorCode::NotFound);
    assert!(changed);
    assert_eq!(ids(&svc.keyboard(UID)), [1, 3]);
}
