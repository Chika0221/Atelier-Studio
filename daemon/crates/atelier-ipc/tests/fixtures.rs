//! protocol/fixtures/*.jsonl の全行を「デコード → エンコード → 再デコード」して同じ値に戻るか（ipc.md §8）。

use std::collections::HashMap;

use atelier_ipc::message::*;
use serde_json::Value;

const REQUESTS: &str = include_str!("../../../../protocol/fixtures/requests.jsonl");
const RESPONSES: &str = include_str!("../../../../protocol/fixtures/responses.jsonl");
const EVENTS: &str = include_str!("../../../../protocol/fixtures/events.jsonl");

fn lines(s: &str) -> impl Iterator<Item = &str> {
    s.lines().filter(|l| !l.trim().is_empty())
}

fn value(s: &str) -> Value {
    serde_json::from_str(s).unwrap()
}

#[test]
fn requests_round_trip() {
    for line in lines(REQUESTS) {
        let DecodedRequest::Ok { id, request } = decode_request(line).unwrap() else {
            panic!("要求として読めません: {line}");
        };
        let encoded = encode_request(id, &request);
        assert_eq!(value(&encoded), value(line), "往復で値が変わりました: {line}");
    }
}

/// 型付きで result を読み、書き戻して同じ値になるか。
fn typed_round_trip<T: serde::de::DeserializeOwned + serde::Serialize>(v: &Value) {
    let typed: T = serde_json::from_value(v.clone()).unwrap_or_else(|e| panic!("{e}: {v}"));
    assert_eq!(&serde_json::to_value(&typed).unwrap(), v);
}

#[test]
fn responses_round_trip_and_match_request_types() {
    // 応答の id → 要求の method
    let methods: HashMap<u64, String> = lines(REQUESTS)
        .map(|l| {
            let v = value(l);
            (
                v["id"].as_u64().unwrap(),
                v["method"].as_str().unwrap().to_owned(),
            )
        })
        .collect();

    for line in lines(RESPONSES) {
        let resp = Response::decode(line).unwrap();
        assert_eq!(
            value(&resp.encode()),
            value(line),
            "往復で値が変わりました: {line}"
        );

        match &resp.outcome {
            // `no_wait` で承認待ちに入った応答は、要求の method に関係なく同じ形（§4.41）
            Ok(result) if result.get("queued").is_some() => typed_round_trip::<QueuedResult>(result),
            Ok(result) => {
                let method = methods
                    .get(&resp.id)
                    .unwrap_or_else(|| panic!("id {} の要求がありません", resp.id));
                match method.as_str() {
                    METHOD_HELLO => typed_round_trip::<HelloResult>(result),
                    METHOD_DIAGNOSTICS_GET => typed_round_trip::<Diagnostics>(result),
                    METHOD_VIAL_MODE_GET | METHOD_VIAL_MODE_SET => typed_round_trip::<VialMode>(result),
                    METHOD_KEYBOARD_GET => typed_round_trip::<KeyboardStatus>(result),
                    METHOD_KEYMAP_GET => typed_round_trip::<KeymapResult>(result),
                    METHOD_KEYMAP_SET_KEY => typed_round_trip::<SetKeyResult>(result),
                    METHOD_KEYMAP_APPLY => typed_round_trip::<ApplyResult>(result),
                    METHOD_MACRO_LIST => typed_round_trip::<MacroListResult>(result),
                    METHOD_MACRO_GET => typed_round_trip::<MacroGetResult>(result),
                    METHOD_MACRO_PLAN => typed_round_trip::<MacroPlanResult>(result),
                    METHOD_MACRO_APPLY => typed_round_trip::<MacroApplyResult>(result),
                    METHOD_MACRO_TEST => typed_round_trip::<MacroTestResult>(result),
                    METHOD_ACTION_LIST => typed_round_trip::<ActionListResult>(result),
                    METHOD_ACTION_GET => typed_round_trip::<ActionGetResult>(result),
                    METHOD_ACTION_PLAN => typed_round_trip::<ActionPlanResult>(result),
                    METHOD_ACTION_APPLY => typed_round_trip::<ActionApplyResult>(result),
                    METHOD_HISTORY_LIST => typed_round_trip::<HistoryListResult>(result),
                    METHOD_HISTORY_GET => typed_round_trip::<HistoryGetResult>(result),
                    METHOD_HISTORY_UNDO | METHOD_HISTORY_REDO | METHOD_HISTORY_GOTO => {
                        typed_round_trip::<HistoryMoveResult>(result)
                    }
                    METHOD_HISTORY_UNDO_NOW | METHOD_HISTORY_REDO_NOW => {
                        typed_round_trip::<HistoryWriteResult>(result)
                    }
                    METHOD_APPROVAL_LIST => typed_round_trip::<ApprovalListResult>(result),
                    METHOD_APPROVAL_APPROVE | METHOD_APPROVAL_REJECT => {
                        typed_round_trip::<ApprovalResolved>(result)
                    }
                    METHOD_APPROVAL_STATUS => typed_round_trip::<ApprovalStatusResult>(result),
                    METHOD_AUDIT_LIST => typed_round_trip::<AuditListResult>(result),
                    METHOD_BUNDLE_EXPORT => typed_round_trip::<BundleExportResult>(result),
                    METHOD_BUNDLE_INSPECT => typed_round_trip::<BundleInspectResult>(result),
                    METHOD_BUNDLE_IMPORT => typed_round_trip::<BundleImportResult>(result),
                    METHOD_ACTION_CREATE => typed_round_trip::<ActionCreateResult>(result),
                    METHOD_AUDIO_LIST => typed_round_trip::<AudioState>(result),
                    METHOD_AUDIO_SET_VOLUME | METHOD_AUDIO_SET_MUTE => typed_round_trip::<AudioApp>(result),
                    METHOD_MACRO_REQUEST_APPLY => typed_round_trip::<MacroApplyResult>(result),
                    METHOD_MACRO_REQUEST_TEST => typed_round_trip::<MacroTestResult>(result),
                    METHOD_APPROVAL_APPROVE_MACRO => typed_round_trip::<ApprovalResolved>(result),
                    METHOD_TRIAL_GET => typed_round_trip::<TrialGetResult>(result),
                    METHOD_TRIAL_KEEP | METHOD_TRIAL_REVERT => typed_round_trip::<TrialEnded>(result),
                    other => panic!("未知の method: {other}"),
                }
            }
            Err(e) => {
                // ErrorCode の enum として読めること（= ipc.md §6 にあるコード）
                let _ = e.code;
                // data があるものは、決めた型で読めること（ipc.md §4.7）
                if let Some(data) = &e.data {
                    match e.code {
                        ErrorCode::Conflict => typed_round_trip::<ApplyConflictData>(data),
                        ErrorCode::VerifyFailed | ErrorCode::DeviceError => {
                            typed_round_trip::<ApplyPartialData>(data)
                        }
                        ErrorCode::GuardrailBlocked => typed_round_trip::<GuardrailData>(data),
                        other => panic!("data の型が決まっていないコード: {other:?}"),
                    }
                }
            }
        }
    }
}

#[test]
fn events_round_trip() {
    for line in lines(EVENTS) {
        let ev = Event::decode(line).unwrap_or_else(|e| panic!("{e}: {line}"));
        assert_eq!(value(&ev.encode()), value(line), "往復で値が変わりました: {line}");
    }
}

#[test]
fn unknown_keys_are_ignored() {
    let line = r#"{"id":9,"method":"keyboard.get","params":{"future":1},"extra":true}"#;
    assert_eq!(
        decode_request(line).unwrap(),
        DecodedRequest::Ok {
            id: 9,
            request: Request::KeyboardGet
        }
    );
    let ev = Event::decode(r#"{"event":"vial_mode.changed","data":{"active":true,"x":1}}"#).unwrap();
    assert_eq!(ev, Event::VialModeChanged(VialMode { active: true }));
}

#[test]
fn invalid_params_and_unknown_method_keep_id() {
    let d = decode_request(r#"{"id":3,"method":"keymap.set_key","params":{"layer":0}}"#).unwrap();
    assert!(matches!(d, DecodedRequest::Invalid { id: 3, error } if error.code == ErrorCode::InvalidParams));
    let d = decode_request(r#"{"id":4,"method":"foo.bar","params":{}}"#).unwrap();
    assert!(matches!(d, DecodedRequest::Invalid { id: 4, error } if error.code == ErrorCode::UnknownMethod));
    // keycode が 16bit を超える
    let d = decode_request(
        r#"{"id":5,"method":"keymap.set_key","params":{"layer":0,"row":0,"col":0,"keycode":70000,"expected":0}}"#,
    )
    .unwrap();
    assert!(matches!(d, DecodedRequest::Invalid { id: 5, .. }));
}

#[test]
fn apply_rejects_malformed_changes() {
    // changes が無い
    let d = decode_request(r#"{"id":6,"method":"keymap.apply","params":{}}"#).unwrap();
    assert!(matches!(d, DecodedRequest::Invalid { id: 6, error } if error.code == ErrorCode::InvalidParams));
    // expected が無い
    let d = decode_request(
        r#"{"id":7,"method":"keymap.apply","params":{"changes":[{"layer":0,"row":0,"col":0,"keycode":4}]}}"#,
    )
    .unwrap();
    assert!(matches!(d, DecodedRequest::Invalid { id: 7, .. }));
}

#[test]
fn error_without_data_has_no_data_key() {
    // data は任意。無ければ書かない（古いクライアントと同じ形）
    let line = Response::err(1, ErrorBody::new(ErrorCode::Conflict, "x")).encode();
    assert!(!value(&line)["error"].as_object().unwrap().contains_key("data"));
    let with = ErrorBody::new(ErrorCode::Conflict, "x").with_data(&ApplyConflictData { conflicts: vec![] });
    assert_eq!(with.data, Some(serde_json::json!({"conflicts": []})));
}

#[test]
fn macro_plan_rejects_malformed_params() {
    // op が無い・未知の op
    let d = decode_request(r#"{"id":1,"method":"macro.plan","params":{"id":"x"}}"#).unwrap();
    assert!(matches!(d, DecodedRequest::Invalid { error, .. } if error.code == ErrorCode::InvalidParams));
    let d = decode_request(r#"{"id":2,"method":"macro.plan","params":{"op":"rename","id":"x"}}"#).unwrap();
    assert!(matches!(d, DecodedRequest::Invalid { .. }));
    // update に base_revision が無い
    let d = decode_request(
        r#"{"id":3,"method":"macro.plan","params":{"op":"update","macro":{"id":"x","name":"x","actions":[]}}}"#,
    )
    .unwrap();
    assert!(matches!(d, DecodedRequest::Invalid { .. }));
    // 未知のアクション type
    let d = decode_request(
        r#"{"id":4,"method":"macro.plan","params":{"op":"create","macro":{"id":"x","name":"x","actions":[{"type":"shout"}]}}}"#,
    )
    .unwrap();
    assert!(matches!(d, DecodedRequest::Invalid { .. }));
    // apply に plan_id が無い（plan_id なしの書き込み口は無い）
    let d = decode_request(r#"{"id":5,"method":"macro.apply","params":{}}"#).unwrap();
    assert!(matches!(d, DecodedRequest::Invalid { .. }));
    let d = decode_request(r#"{"id":6,"method":"action.apply","params":{"id":"x"}}"#).unwrap();
    assert!(matches!(d, DecodedRequest::Invalid { .. }));
}

#[test]
fn macro_executed_has_no_content_fields() {
    // イベントの形に、テキストや出力を入れる場所が無いこと（G9）
    let ev = Event::MacroExecuted(MacroExecuted {
        id: "m".into(),
        ok: false,
        error_code: Some(ErrorCode::ExecutionFailed),
        message: Some("x".into()),
    });
    let v = value(&ev.encode());
    let keys: Vec<&str> = v["data"]
        .as_object()
        .unwrap()
        .keys()
        .map(String::as_str)
        .collect();
    assert_eq!(keys, ["error_code", "id", "message", "ok"]);
}

#[test]
fn diagnostics_without_uinput_still_reads() {
    // 古いデーモン（uinput なし）の形も読める
    let d: Diagnostics =
        serde_json::from_str(r#"{"hid":{"status":"ok"},"audio":{"status":"ok"},"udev":{"status":"ok"}}"#)
            .unwrap();
    assert_eq!(d.uinput, None);
}

#[test]
fn history_entry_is_flat_and_apply_history_goto_is_optional() {
    // target と before / after は平らに並ぶ（ipc.md「HistoryEntry」）
    let state = KeymapState {
        layers: 1,
        rows: 1,
        cols: 2,
        keymap: vec![vec![vec![4, 5]]],
    };
    let mut after = state.clone();
    after.keymap[0][0][1] = 6;
    let entry = HistoryEntry {
        id: 1,
        at: "2026-12-19T00:00:00Z".into(),
        source: HistorySource::Gui,
        summary: "x".into(),
        change: HistoryChange::Keymap {
            before: state.clone(),
            after: after.clone(),
        },
        approval: None,
    };
    let v = serde_json::to_value(&entry).unwrap();
    assert_eq!(v["target"], "keymap");
    assert_eq!(v["before"]["keymap"], serde_json::json!([[[4, 5]]]));
    assert!(v.get("approval").is_none());
    assert_eq!(serde_json::from_value::<HistoryEntry>(v).unwrap(), entry);
    let s = entry.to_summary();
    assert_eq!(s.changed_count, 1);
    assert_eq!(
        s.changes,
        vec![KeyDiff {
            layer: 0,
            row: 0,
            col: 1,
            before: 5,
            after: 6
        }]
    );

    // history_goto は無くても読める（古い GUI）
    let d = decode_request(
        r#"{"id":1,"method":"keymap.apply","params":{"changes":[{"layer":0,"row":0,"col":0,"keycode":4,"expected":5}]}}"#,
    )
    .unwrap();
    let DecodedRequest::Ok {
        request: Request::KeymapApply(p),
        ..
    } = d
    else {
        panic!("{d:?}");
    };
    assert_eq!(p.history_goto, None);
    // goto の id は int
    let d = decode_request(r#"{"id":2,"method":"history.goto","params":{"id":"x"}}"#).unwrap();
    assert!(matches!(d, DecodedRequest::Invalid { .. }));
}
