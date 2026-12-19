//! `keymap.apply` のガードレール（上位仕様 7.7.5.3）を、呼び出し元に合わせて評価する。
//!
//! 検査そのもの（G3・G4）は I/O の無い `atelier_core::guard`。ここは
//! 「呼び出し元が非対話なら止める / 対話的なら警告だけ」の振り分けと、G5（件数の上限）を足す。
//!
//! | | GUI | 対話的な CLI | 非対話（エージェント） |
//! | --- | --- | --- | --- |
//! | G3 脱出経路 | 検査しない | 警告 | **拒否** |
//! | G4 禁止キーコード | `QK_BOOT` だけ拒否（既存） | `QK_BOOT` は拒否、他は警告 | **拒否** |
//! | G5 件数の上限 | — | — | **拒否** |
//!
//! `QK_BOOT` は GUI と同じく誰からも書かせない（`keycode::is_forbidden`。上位仕様の「対話的は警告のみ」より
//! 厳しいが、GUI の既存の挙動と揃えた）。

use atelier_core::guard::{self, Write};
use atelier_core::keycode::KeycodeVersion;
use atelier_ipc::message::{ApplyParams, Caller, ClientKind, FindingDto, GuardReport, KeymapState};

/// G5: 非対話の1回の apply で変えられるキー数（上位仕様 7.7.5.3 の既定）。
pub const MAX_CHANGES: u32 = 24;

/// `before` の上に `p` を重ねた後の状態と、実際に変わるセル（現在と値が違うもの）。
pub fn apply_to(before: &KeymapState, p: &ApplyParams) -> (KeymapState, Vec<Write>) {
    let mut after = before.clone();
    let mut writes = Vec::new();
    for c in &p.changes {
        let cell = after
            .keymap
            .get_mut(c.layer as usize)
            .and_then(|l| l.get_mut(c.row as usize))
            .and_then(|r| r.get_mut(c.col as usize));
        // 範囲外は別の検査（invalid_params）が扱う
        if let Some(cell) = cell
            && *cell != c.keycode
        {
            *cell = c.keycode;
            writes.push(Write {
                layer: c.layer,
                row: c.row,
                col: c.col,
                keycode: c.keycode,
            });
        }
    }
    (after, writes)
}

/// ガードレールを評価する。GUI（`ClientKind::Gui`）には検査をかけない（`None`）。
pub fn evaluate(
    version: KeycodeVersion,
    caller: Caller,
    before: &KeymapState,
    p: &ApplyParams,
) -> Option<GuardReport> {
    if caller.kind != ClientKind::Cli {
        return None;
    }
    let agentic = caller.is_agentic();
    let (after, writes) = apply_to(before, p);
    let mut findings = Vec::new();

    // G4: 1キーずつ見て、止めるかどうかを決める
    for w in &writes {
        for f in guard::check_forbidden(version, &[*w]) {
            findings.push(dto(f, agentic || w.keycode == version.qk_boot()));
        }
    }
    // G3
    for f in guard::check_escape(version, &before.keymap, &after.keymap) {
        findings.push(dto(f, agentic));
    }
    // G5（非対話だけ）
    let changed_count = writes.len() as u32;
    if agentic && changed_count > MAX_CHANGES {
        findings.push(FindingDto {
            guard: "G5".into(),
            code: "too_many_changes".into(),
            message: format!(
                "1回の apply で変えられるのは {MAX_CHANGES} キーまでです（{changed_count} キー）。レイヤーやエリアごとに分けて、1回ずつ承認を受けてください"
            ),
            blocking: true,
        });
    }

    Some(GuardReport {
        blocked: findings.iter().any(|f| f.blocking),
        findings,
        approval_required: agentic,
        changed_count,
        max_changes: MAX_CHANGES,
    })
}

fn dto(f: guard::Finding, blocking: bool) -> FindingDto {
    FindingDto {
        guard: f.guard.into(),
        code: f.code.into(),
        message: f.message,
        blocking,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use atelier_ipc::message::ApplyChange;

    /// 1 レイヤー・1 行に A〜Z・Enter・Esc・Bspc（29 キー）。
    fn board() -> KeymapState {
        let mut row: Vec<u16> = (0x04..=0x1D).collect();
        row.extend([0x28, 0x29, 0x2A]);
        KeymapState {
            layers: 1,
            rows: 1,
            cols: row.len() as u8,
            keymap: vec![vec![row]],
        }
    }

    fn params(state: &KeymapState, edits: &[(usize, u16)]) -> ApplyParams {
        ApplyParams {
            changes: edits
                .iter()
                .map(|&(col, keycode)| ApplyChange {
                    layer: 0,
                    row: 0,
                    col: col as u8,
                    keycode,
                    expected: state.keymap[0][0][col],
                })
                .collect(),
            ..Default::default()
        }
    }

    const V6: KeycodeVersion = KeycodeVersion::V6;

    #[test]
    fn gui_is_not_checked() {
        let b = board();
        assert!(evaluate(V6, Caller::gui(), &b, &params(&b, &[(0, 0)])).is_none());
    }

    #[test]
    fn all_no_is_blocked_for_agents_and_warned_for_humans() {
        let b = board();
        let all: Vec<(usize, u16)> = (0..29).map(|c| (c, 0)).collect();
        let p = params(&b, &all);
        let agent = evaluate(V6, Caller::cli_agent(), &b, &p).unwrap();
        assert!(agent.blocked);
        assert!(agent.approval_required);
        assert!(agent.findings.iter().any(|f| f.guard == "G3" && f.blocking));
        // 29 キーなので G5 にも掛かる
        assert!(agent.findings.iter().any(|f| f.guard == "G5"));
        let human = evaluate(V6, Caller::cli_interactive(), &b, &p).unwrap();
        assert!(!human.blocked, "対話的は警告だけ: {human:?}");
        assert!(!human.approval_required);
        assert!(human.findings.iter().any(|f| f.guard == "G3" && !f.blocking));
        assert!(human.findings.iter().all(|f| f.guard != "G5"));
    }

    #[test]
    fn qk_boot_is_always_blocking_other_dangerous_keys_depend_on_caller() {
        let b = board();
        let boot = evaluate(V6, Caller::cli_interactive(), &b, &params(&b, &[(26, 0x7C00)])).unwrap();
        assert!(boot.blocked);
        let clear = params(&b, &[(26, 0x7C03)]);
        assert!(
            !evaluate(V6, Caller::cli_interactive(), &b, &clear)
                .unwrap()
                .blocked
        );
        assert!(evaluate(V6, Caller::cli_agent(), &b, &clear).unwrap().blocked);
    }

    #[test]
    fn limit_is_24_keys() {
        let b = board();
        // Enter/Esc/Bspc は残したいので、英字 25 個を別の英字に入れ替える（件数だけ見る）
        let edits: Vec<(usize, u16)> = (0..25).map(|c| (c, 0x2C)).collect(); // KC_SPC
        let r = evaluate(V6, Caller::cli_agent(), &b, &params(&b, &edits)).unwrap();
        assert!(r.findings.iter().any(|f| f.code == "too_many_changes"), "{r:?}");
        let ok: Vec<(usize, u16)> = (0..24).map(|c| (c, 0x2C)).collect();
        let r = evaluate(V6, Caller::cli_agent(), &b, &params(&b, &ok)).unwrap();
        assert!(r.findings.iter().all(|f| f.code != "too_many_changes"));
    }
}
