//! `atelier layout` と `atelier keymap show`（どちらも読み取りだけ）。

use atelier_ipc::message::{KeymapResult, Request};
use serde_json::{Value, json};

use crate::ascii::{self, short_name};
use crate::commands::{CmdResult, Ctx, call};
use crate::error::CliError;
use crate::geometry::{PlacedKey, place_keys};
use crate::yaml::{position_name, version_of};

fn read(ctx: &mut Ctx) -> Result<KeymapResult, CliError> {
    let mut c = ctx.connect()?;
    call(&mut c, Request::KeymapGet)
}

fn keycode_at(km: &KeymapResult, layer: u8, row: u8, col: u8) -> u16 {
    km.keymap
        .get(usize::from(layer))
        .and_then(|l| l.get(usize::from(row)))
        .and_then(|r| r.get(usize::from(col)))
        .copied()
        .unwrap_or(0)
}

/// 中心の x が配列図の中央より左か右か。指の担当や実際の手は配列データに無いので、位置だけの目安。
fn side_by_x(k: &PlacedKey, middle: f64) -> &'static str {
    if k.cx < middle - 0.25 {
        "left"
    } else if k.cx > middle + 0.25 {
        "right"
    } else {
        "center"
    }
}

fn round2(v: f64) -> f64 {
    (v * 100.0).round() / 100.0
}

pub fn layout(ctx: &mut Ctx) -> CmdResult {
    let km = read(ctx)?;
    let version = version_of(&km);
    let mut keys = place_keys(&km.layout);
    keys.sort_by(|a, b| a.cy.total_cmp(&b.cy).then(a.cx.total_cmp(&b.cx)));
    let left = keys
        .iter()
        .map(|k| k.cx - k.w / 2.0)
        .fold(f64::INFINITY, f64::min);
    let right = keys
        .iter()
        .map(|k| k.cx + k.w / 2.0)
        .fold(f64::NEG_INFINITY, f64::max);
    let middle = (left + right) / 2.0;

    let mut human = String::from("座標      x      y     w    h  回転  左右(x)  レイヤー0\n");
    let mut list: Vec<Value> = Vec::new();
    for k in &keys {
        let pos = position_name(k.row, k.col);
        let side = side_by_x(k, middle);
        let code = keycode_at(&km, 0, k.row, k.col);
        let label = short_name(version, code);
        let side_text = match side {
            "left" => "左",
            "right" => "右",
            _ => "中央",
        };
        human.push_str(&format!(
            "{pos:<7} {:>5.2}  {:>5.2}  {:>4.2} {:>4.2}  {:>4.0}  {side_text}       {label}\n",
            k.x, k.y, k.w, k.h, k.r
        ));
        list.push(json!({
            "position": pos,
            "row": k.row,
            "col": k.col,
            "x": round2(k.x),
            "y": round2(k.y),
            "w": k.w,
            "h": k.h,
            "r": k.r,
            "center_x": round2(k.cx),
            "center_y": round2(k.cy),
            "side_by_x": side,
            "label": label,
            "keycode": atelier_core::keycode_names::format_keycode(version, code),
        }));
    }
    human.push_str(&format!(
        "{} キー。単位は 1u（標準のキー1個の幅）。左右は x 座標だけから分けた目安です。\n",
        keys.len()
    ));
    ctx.emit(
        "layout",
        json!({"rows": km.rows, "cols": km.cols, "layers": km.layers, "keys": list}),
        &human,
    );
    Ok(())
}

pub fn keymap_show(ctx: &mut Ctx, layer: Option<u8>) -> CmdResult {
    let km = read(ctx)?;
    if let Some(n) = layer
        && n >= km.layers
    {
        return Err(CliError::usage(
            "INVALID_ARGS",
            format!("レイヤー {n} はありません"),
            format!("0〜{} を指定してください", km.layers.saturating_sub(1)),
        ));
    }
    let version = version_of(&km);
    let keys = place_keys(&km.layout);
    let targets: Vec<u8> = match layer {
        Some(n) => vec![n],
        None => (0..km.layers).collect(),
    };

    let mut human = String::new();
    let mut layers: Vec<Value> = Vec::new();
    for n in targets {
        let drawing = ascii::draw(version, &keys, |row, col| keycode_at(&km, n, row, col));
        human.push_str(&format!("レイヤー {n}\n{}", drawing.text));
        for (mark, name) in &drawing.legend {
            human.push_str(&format!("  {mark} = {name}\n"));
        }
        human.push('\n');
        let legend: serde_json::Map<String, Value> = drawing
            .legend
            .into_iter()
            .map(|(mark, name)| (mark, json!(name)))
            .collect();
        let values: serde_json::Map<String, Value> = keys
            .iter()
            .map(|k| {
                let code = keycode_at(&km, n, k.row, k.col);
                (
                    position_name(k.row, k.col),
                    json!(atelier_core::keycode_names::format_keycode(version, code)),
                )
            })
            .collect();
        layers.push(json!({"index": n, "ascii": drawing.text, "legend": legend, "keys": values}));
    }
    human.push_str(
        "__ = 透過（KC_TRNS）、XX = 何もしない（KC_NO）。KC_ は省略。座標は `atelier layout` で確かめます。",
    );
    ctx.emit("keymap show", json!({"layers": layers}), &human);
    Ok(())
}
