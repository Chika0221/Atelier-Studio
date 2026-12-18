//! Vial の配列定義（vial.json）の解釈。
//!
//! vial.json の `layouts.keymap` は [KLE（keyboard-layout-editor）](http://www.keyboard-layout-editor.com/)
//! の raw データ。各キーのラベルに Vial 固有の意味がある（vial-gui `protocol/keyboard_comm.py` の
//! `reload_layout` と `kle_serial.py` を根拠に移植した）:
//!
//! | 並べ替え後のラベル位置 | 意味 |
//! | --- | --- |
//! | 0（左上） | `"row,col"`（マトリクス座標） |
//! | 4（中央手前）が `"e"` | エンコーダ。0 番に `"idx,dir"` |
//! | 8（右下） | `"layout_index,layout_option"`（レイアウトオプション） |
//!
//! KLE のラベルは改行区切りで、配置フラグ `a`（既定 4）に応じて位置を並べ替える（`labelMap`）。
//!
//! レイアウトオプションの値（VIA の `id_layout_options`）は、各オプションのビットを
//! **先頭のオプションが上位ビット**になるように詰めた整数（vial-gui `editor/layout_editor.py` の
//! `pack` / `unpack`: "VIA stores option choices backwards"）。

use serde_json::Value;
use thiserror::Error;

#[derive(Debug, Error)]
pub enum LayoutError {
    #[error("vial.json の JSON として読めません: {0}")]
    Json(#[from] serde_json::Error),
    #[error("vial.json に必要な項目がありません: {0}")]
    Missing(&'static str),
    #[error("KLE の形式が不正です: {0}")]
    Kle(String),
    #[error("キー ({row},{col}) がマトリクス（rows={rows}, cols={cols}）の外を指しています")]
    MatrixOutOfRange { row: u32, col: u32, rows: u8, cols: u8 },
}

/// 配列図の上のキー1個（マトリクスに対応するもの）。座標の単位は KLE の 1u。
#[derive(Debug, Clone, PartialEq)]
pub struct LayoutKey {
    pub row: u8,
    pub col: u8,
    pub x: f64,
    pub y: f64,
    pub w: f64,
    pub h: f64,
    /// 回転角（度、時計回り）。
    pub r: f64,
    /// 回転の中心 x。
    pub rx: f64,
    /// 回転の中心 y。
    pub ry: f64,
    /// レイアウトオプションの番号。オプションに属さないキーは `None`。
    pub layout_index: Option<u32>,
    /// そのオプションの選択肢番号。
    pub layout_option: Option<u32>,
}

/// レイアウトオプション1つ。
#[derive(Debug, Clone, PartialEq)]
pub struct LayoutLabel {
    pub name: String,
    /// 選択肢の名前。空ならオン / オフの2択（1 ビット）。
    pub options: Vec<String>,
}

impl LayoutLabel {
    /// このオプションが使うビット数。
    fn bit_size(&self) -> u32 {
        if self.options.is_empty() {
            1
        } else {
            // (n - 1).bit_length()
            let n = self.options.len() as u32;
            if n <= 1 { 0 } else { 32 - (n - 1).leading_zeros() }
        }
    }
}

/// 解釈済みの配列定義。
#[derive(Debug, Clone, PartialEq)]
pub struct VialDefinition {
    pub name: Option<String>,
    pub rows: u8,
    pub cols: u8,
    pub labels: Vec<LayoutLabel>,
    pub keys: Vec<LayoutKey>,
    /// エンコーダの数（今回は表示・編集しない。数だけ持つ）。
    pub encoder_count: u32,
}

impl VialDefinition {
    /// vial.json の文字列から作る。
    pub fn parse(json: &str) -> Result<Self, LayoutError> {
        let v: Value = serde_json::from_str(json)?;
        let matrix = v.get("matrix").ok_or(LayoutError::Missing("matrix"))?;
        let rows = matrix
            .get("rows")
            .and_then(Value::as_u64)
            .ok_or(LayoutError::Missing("matrix.rows"))?;
        let cols = matrix
            .get("cols")
            .and_then(Value::as_u64)
            .ok_or(LayoutError::Missing("matrix.cols"))?;
        let rows = u8::try_from(rows).map_err(|_| LayoutError::Missing("matrix.rows（255 以下）"))?;
        let cols = u8::try_from(cols).map_err(|_| LayoutError::Missing("matrix.cols（255 以下）"))?;

        let layouts = v.get("layouts").ok_or(LayoutError::Missing("layouts"))?;
        let kle = layouts
            .get("keymap")
            .ok_or(LayoutError::Missing("layouts.keymap"))?;
        let labels = parse_labels(layouts.get("labels"));
        let parsed = parse_kle(kle)?;

        let mut keys = Vec::new();
        let mut encoder_count = 0;
        for k in parsed {
            // エンコーダ: 中央手前のラベルが "e"
            if k.labels[4].as_deref() == Some("e") {
                if let Some((idx, _dir)) = k.labels[0].as_deref().and_then(parse_pair) {
                    encoder_count = encoder_count.max(idx + 1);
                }
                continue;
            }
            // decal（飾り）は vial-gui でも最終的に表示から外している
            if k.decal {
                continue;
            }
            let Some((row, col)) = k.labels[0].as_deref().and_then(parse_pair) else {
                // "row,col" を持たないキーはマトリクスに対応しないので描かない
                continue;
            };
            if row >= rows as u32 || col >= cols as u32 {
                return Err(LayoutError::MatrixOutOfRange { row, col, rows, cols });
            }
            let (layout_index, layout_option) = match k.labels[8].as_deref().and_then(parse_pair) {
                Some((i, o)) => (Some(i), Some(o)),
                None => (None, None),
            };
            keys.push(LayoutKey {
                row: row as u8,
                col: col as u8,
                x: k.x,
                y: k.y,
                w: k.w,
                h: k.h,
                r: k.r,
                rx: k.rx,
                ry: k.ry,
                layout_index,
                layout_option,
            });
        }

        let name = v.get("name").and_then(Value::as_str).map(str::to_owned);
        Ok(Self {
            name,
            rows,
            cols,
            labels,
            keys,
            encoder_count,
        })
    }

    /// VIA の `layout_options` の整数を、オプションごとの選択肢番号に分解する。
    pub fn decode_layout_options(&self, value: u32) -> Vec<u32> {
        let mut out = vec![0; self.labels.len()];
        let mut rest = value;
        // 最後のオプションが最下位ビット
        for (i, label) in self.labels.iter().enumerate().rev() {
            let bits = label.bit_size();
            let mask = if bits >= 32 { u32::MAX } else { (1u32 << bits) - 1 };
            out[i] = rest & mask;
            rest = if bits >= 32 { 0 } else { rest >> bits };
        }
        out
    }

    /// (row, col) が配列図に載っているキーか。
    pub fn has_key(&self, row: u8, col: u8) -> bool {
        self.keys.iter().any(|k| k.row == row && k.col == col)
    }
}

fn parse_pair(s: &str) -> Option<(u32, u32)> {
    let (a, b) = s.split_once(',')?;
    Some((a.trim().parse().ok()?, b.trim().parse().ok()?))
}

fn parse_labels(v: Option<&Value>) -> Vec<LayoutLabel> {
    let Some(Value::Array(items)) = v else {
        return Vec::new();
    };
    items
        .iter()
        .filter_map(|item| match item {
            Value::String(name) => Some(LayoutLabel {
                name: name.clone(),
                options: Vec::new(),
            }),
            Value::Array(parts) => {
                let mut it = parts.iter().filter_map(Value::as_str).map(str::to_owned);
                let name = it.next()?;
                Some(LayoutLabel {
                    name,
                    options: it.collect(),
                })
            }
            _ => None,
        })
        .collect()
}

/// KLE を解釈した生のキー。
#[derive(Debug, Clone)]
struct KleKey {
    labels: [Option<String>; 12],
    x: f64,
    y: f64,
    w: f64,
    h: f64,
    r: f64,
    rx: f64,
    ry: f64,
    decal: bool,
}

/// kle-serial の `labelMap`（配置フラグごとのラベル並べ替え表）。
const LABEL_MAP: [[i8; 12]; 8] = [
    [0, 6, 2, 8, 9, 11, 3, 5, 1, 4, 7, 10],
    [1, 7, -1, -1, 9, 11, 4, -1, -1, -1, -1, 10],
    [3, -1, 5, -1, 9, 11, -1, -1, 4, -1, -1, 10],
    [4, -1, -1, -1, 9, 11, -1, -1, -1, -1, -1, 10],
    [0, 6, 2, 8, 10, -1, 3, 5, 1, 4, 7, -1],
    [1, 7, -1, -1, 10, -1, 4, -1, -1, -1, -1, -1],
    [3, -1, 5, -1, 10, -1, -1, -1, 4, -1, -1, -1],
    [4, -1, -1, -1, 10, -1, -1, -1, -1, -1, -1, -1],
];

fn reorder_labels(raw: &str, align: usize) -> [Option<String>; 12] {
    let mut out: [Option<String>; 12] = Default::default();
    let map = &LABEL_MAP[align.min(7)];
    for (i, part) in raw.split('\n').enumerate().take(12) {
        if part.is_empty() {
            continue;
        }
        let to = map[i];
        if to >= 0 {
            out[to as usize] = Some(part.to_owned());
        }
    }
    out
}

fn num(item: &serde_json::Map<String, Value>, key: &str) -> Option<f64> {
    item.get(key).and_then(Value::as_f64)
}

/// KLE の raw データを読む（vial-gui `kle_serial.py` の `deserialize` のうち、位置と寸法とラベルだけ）。
fn parse_kle(kle: &Value) -> Result<Vec<KleKey>, LayoutError> {
    let rows = kle
        .as_array()
        .ok_or_else(|| LayoutError::Kle("配列ではありません".into()))?;

    // 「次のキー」の状態
    let (mut x, mut y) = (0.0_f64, 0.0_f64);
    let (mut w, mut h) = (1.0_f64, 1.0_f64);
    let (mut r, mut rx, mut ry) = (0.0_f64, 0.0_f64, 0.0_f64);
    let (mut cluster_x, mut cluster_y) = (0.0_f64, 0.0_f64);
    let mut decal = false;
    let mut align = 4usize;
    let mut keys = Vec::new();

    for (ri, row) in rows.iter().enumerate() {
        match row {
            Value::Array(items) => {
                for (ki, item) in items.iter().enumerate() {
                    match item {
                        Value::String(label) => {
                            keys.push(KleKey {
                                labels: reorder_labels(label, align),
                                x,
                                y,
                                w,
                                h,
                                r,
                                rx,
                                ry,
                                decal,
                            });
                            x += w;
                            w = 1.0;
                            h = 1.0;
                            decal = false;
                        }
                        Value::Object(props) => {
                            let has_rot = props.contains_key("r")
                                || props.contains_key("rx")
                                || props.contains_key("ry");
                            if ki != 0 && has_rot {
                                return Err(LayoutError::Kle(
                                    "回転は行の最初のキーにしか指定できません".into(),
                                ));
                            }
                            if let Some(v) = num(props, "r") {
                                r = v;
                            }
                            if let Some(v) = num(props, "rx") {
                                rx = v;
                                cluster_x = v;
                                x = cluster_x;
                                y = cluster_y;
                            }
                            if let Some(v) = num(props, "ry") {
                                ry = v;
                                cluster_y = v;
                                x = cluster_x;
                                y = cluster_y;
                            }
                            if let Some(v) = props.get("a").and_then(Value::as_u64) {
                                align = v as usize;
                            }
                            if let Some(v) = num(props, "x") {
                                x += v;
                            }
                            if let Some(v) = num(props, "y") {
                                y += v;
                            }
                            if let Some(v) = num(props, "w") {
                                w = v;
                            }
                            if let Some(v) = num(props, "h") {
                                h = v;
                            }
                            if let Some(v) = props.get("d").and_then(Value::as_bool) {
                                decal = v;
                            }
                        }
                        _ => {}
                    }
                }
                // 行の終わり
                y += 1.0;
                x = rx;
            }
            Value::Object(_) if ri == 0 => {
                // 先頭のメタデータ（名前など）。使わない。
            }
            Value::Object(_) => {
                return Err(LayoutError::Kle("メタデータは先頭にしか置けません".into()));
            }
            _ => {}
        }
    }
    Ok(keys)
}

#[cfg(test)]
mod tests {
    use super::*;

    const SAMPLE: &str = r#"{
        "name": "Test Pad",
        "matrix": {"rows": 2, "cols": 3},
        "layouts": {
            "labels": ["Split Space", ["Bottom", "A", "B", "C"]],
            "keymap": [
                {"name": "meta"},
                ["0,0", {"w": 1.5}, "0,1", "0,2"],
                [{"y": 0.5, "d": true}, "deco", "1,0\n\n\n0,0", {"x": -1}, "1,1\n\n\n0,1",
                 "0,0\n\n\n\n\n\n\n\n\ne"],
                [{"r": 15, "rx": 4, "ry": 1}, "1,2\n\n\n1,2"]
            ]
        }
    }"#;

    #[test]
    fn parses_positions_and_labels() {
        let def = VialDefinition::parse(SAMPLE).unwrap();
        assert_eq!(def.name.as_deref(), Some("Test Pad"));
        assert_eq!((def.rows, def.cols), (2, 3));
        assert_eq!(def.encoder_count, 1);
        // decal とエンコーダは除かれる
        assert_eq!(def.keys.len(), 6);

        let k01 = &def.keys[1];
        assert_eq!((k01.row, k01.col, k01.x, k01.y, k01.w), (0, 1, 1.0, 0.0, 1.5));
        let k02 = &def.keys[2];
        assert_eq!(k02.x, 2.5);

        // 2 行目: y=0.5 加算、decal の分 x が進む
        let k10 = &def.keys[3];
        assert_eq!((k10.row, k10.col, k10.x, k10.y), (1, 0, 1.0, 1.5));
        assert_eq!((k10.layout_index, k10.layout_option), (Some(0), Some(0)));
        let k11 = &def.keys[4];
        assert_eq!((k11.x, k11.layout_option), (1.0, Some(1)));

        // 回転したクラスタ: rx/ry に移動してから並ぶ
        let k12 = &def.keys[5];
        assert_eq!((k12.x, k12.y, k12.r, k12.rx, k12.ry), (4.0, 1.0, 15.0, 4.0, 1.0));
        assert_eq!((k12.layout_index, k12.layout_option), (Some(1), Some(2)));

        assert_eq!(
            def.labels[0],
            LayoutLabel {
                name: "Split Space".into(),
                options: vec![]
            }
        );
        assert_eq!(def.labels[1].options, vec!["A", "B", "C"]);
        assert!(def.has_key(1, 2));
        assert!(!def.has_key(1, 9));
    }

    #[test]
    fn decodes_layout_options_backwards() {
        let def = VialDefinition::parse(SAMPLE).unwrap();
        // labels: [bool(1bit), select 3 択(2bit)] → 0b1_10 = 先頭オン・2 番目は C
        assert_eq!(def.decode_layout_options(0b110), vec![1, 2]);
        assert_eq!(def.decode_layout_options(0), vec![0, 0]);
    }

    #[test]
    fn rejects_keys_outside_matrix() {
        let json = r#"{"matrix":{"rows":1,"cols":1},"layouts":{"keymap":[["0,5"]]}}"#;
        assert!(matches!(
            VialDefinition::parse(json),
            Err(LayoutError::MatrixOutOfRange { row: 0, col: 5, .. })
        ));
    }

    #[test]
    fn rejects_missing_matrix() {
        assert!(matches!(
            VialDefinition::parse(r#"{"layouts":{"keymap":[]}}"#),
            Err(LayoutError::Missing("matrix"))
        ));
    }
}
