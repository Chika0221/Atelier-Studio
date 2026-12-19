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
            Ok(result) => {
                let method = methods
                    .get(&resp.id)
                    .unwrap_or_else(|| panic!("id {} の要求がありません", resp.id));
                match method.as_str() {
                    METHOD_HELLO => typed_round_trip::<HelloResult>(result),
                    METHOD_DIAGNOSTICS_GET => typed_round_trip::<Diagnostics>(result),
                    METHOD_VIAL_MODE_GET => typed_round_trip::<VialMode>(result),
                    METHOD_KEYBOARD_GET => typed_round_trip::<KeyboardStatus>(result),
                    METHOD_KEYMAP_GET => typed_round_trip::<KeymapResult>(result),
                    METHOD_KEYMAP_SET_KEY => typed_round_trip::<SetKeyResult>(result),
                    METHOD_KEYMAP_APPLY => typed_round_trip::<ApplyResult>(result),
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
