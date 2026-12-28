# /// script
# requires-python = ">=3.10"
# dependencies = ["fonttools==4.69.1", "skia-pathops==0.9.2"]
# ///
"""assets/icons/*.svg からアイコンフォントと lib/app/app_icons.dart を作る。

使い方: uv run tool/icons/build.py [--preview 出力フォルダ]

描き方の決まりは ICONS.md を参照。フォントは塗りしか持てないので、線はここで輪郭に変える。
"""

import json
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path as File

from fontTools.fontBuilder import FontBuilder
from fontTools.pens.cu2quPen import Cu2QuPen
from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.pens.transformPen import TransformPen
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.svgLib.path import parse_path
from pathops import LineCap, LineJoin, Path, PathOp, op

ROOT = File(__file__).resolve().parents[2]
SVG_DIR = ROOT / "assets/icons"
MANIFEST = ROOT / "tool/icons/icons.json"
FONT = ROOT / "assets/fonts/App_Icons/AppIcons.ttf"
DART = ROOT / "lib/app/app_icons.dart"

CANVAS = 24
WEIGHT = 2  # 線の太さ
CUT = 1.7  # 塗り版で、内側の線をくり抜く太さ
SLASH_CUT = 5  # 斜線のまわりを空ける太さ（線 2 + 両側 1.5）
SCALE = 40  # 1 単位あたりのフォント単位
EM = CANVAS * SCALE


def fill(d):
    # 24 の座標のまま計算すると曲線の近似が粗くなるので、先にフォント単位へ拡大する
    path = Path()
    parse_path(d, TransformPen(path.getPen(), (SCALE, 0, 0, SCALE, 0, 0)))
    return path


def stroke(d, width=WEIGHT):
    path = fill(d)
    path.stroke(width * SCALE, LineCap.ROUND_CAP, LineJoin.ROUND_JOIN, 4)
    path.convertConicsToQuads()
    path.simplify(fix_winding=True)
    return path


def union(*paths):
    result = Path()
    for path in paths:
        result = op(result, path, PathOp.UNION)
    return result


def outline(parts, filled):
    """data-part ごとのパスから、1 つの塗りの輪郭を作る。"""
    body, inner, solid, outer, slash = (parts.get(k) for k in ("body", "inner", "solid", "outer", "slash"))
    shapes = [stroke(outer)] if outer else []
    if body and filled:
        face = union(stroke(body), fill(body))
        if inner:
            face = op(face, stroke(inner, CUT), PathOp.DIFFERENCE)
        if solid:
            face = op(face, fill(solid), PathOp.DIFFERENCE)
        shapes.append(face)
    else:
        shapes += [stroke(d) for d in (body, inner) if d]
        shapes += [fill(solid)] if solid else []
    result = union(*shapes)
    if slash:
        result = union(op(result, stroke(slash, SLASH_CUT), PathOp.DIFFERENCE), stroke(slash))
    result.simplify(fix_winding=True)
    return result


def read_parts(name):
    root = ET.parse(SVG_DIR / f"{name}.svg").getroot()
    return {e.get("data-part"): e.get("d") for e in root.iter() if e.get("data-part")}


def camel(name):
    return re.sub(r"-(\w)", lambda m: m[1].upper(), name)


def build():
    manifest = json.loads(MANIFEST.read_text())
    missing = {f.stem for f in SVG_DIR.glob("*.svg")} - {k.removesuffix("-filled") for k in manifest}
    if missing:
        sys.exit(f"icons.json に無いアイコンがあります: {sorted(missing)}")
    if len(set(manifest.values())) != len(manifest):
        sys.exit("icons.json のコードポイントが重複しています")
    return manifest, {k: outline(read_parts(k.removesuffix("-filled")), k.endswith("-filled")) for k in manifest}


def write_font(manifest, shapes):
    glyphs = {".notdef": TTGlyphPen(None).glyph()}
    for name, shape in shapes.items():
        pen = TTGlyphPen(None)
        # SVG は下向き、フォントは上向きが正なので上下を返す
        shape.draw(TransformPen(Cu2QuPen(pen, max_err=1, reverse_direction=True), (1, 0, 0, -1, 0, EM)))
        glyphs[name] = pen.glyph()
    fb = FontBuilder(EM, isTTF=True)
    fb.setupGlyphOrder(list(glyphs))
    fb.setupCharacterMap({int(code, 16): name for name, code in manifest.items()})
    fb.setupGlyf(glyphs)
    fb.setupHorizontalMetrics({n: (EM, getattr(g, "xMin", 0)) for n, g in glyphs.items()})
    fb.setupHorizontalHeader(ascent=EM, descent=0)
    fb.setupNameTable({"familyName": "AppIcons", "styleName": "Regular"})
    fb.setupOS2(sTypoAscender=EM, sTypoDescender=0, usWinAscent=EM, usWinDescent=0)
    fb.setupPost()
    # 同じ入力から同じファイルができるよう、日時を固定する
    fb.font["head"].created = fb.font["head"].modified = 0
    fb.font.recalcTimestamp = False
    FONT.parent.mkdir(parents=True, exist_ok=True)
    fb.save(FONT)


def write_dart(manifest):
    lines = [
        "// 自動生成（tool/icons/build.py）。直接編集しない。",
        "",
        "import 'package:flutter/widgets.dart';",
        "",
        "/// このアプリのアイコン。描き方の決まりは ICONS.md、元の絵は assets/icons/。",
        "@staticIconProvider",
        "abstract final class AppIcons {",
        "  static const _family = 'AppIcons';",
        "",
    ]
    lines += [f"  static const {camel(n)} = IconData({c}, fontFamily: _family);" for n, c in sorted(manifest.items())]
    DART.write_text("\n".join([*lines, "}", ""]))


def write_preview(shapes, folder):
    folder.mkdir(parents=True, exist_ok=True)
    for name, shape in shapes.items():
        pen = SVGPathPen(None)
        shape.draw(TransformPen(pen, (1 / SCALE, 0, 0, 1 / SCALE, 0, 0)))
        (folder / f"{name}.svg").write_text(
            f'<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none">'
            f'<path fill="currentColor" d="{pen.getCommands()}"/></svg>'
        )


if __name__ == "__main__":
    manifest, shapes = build()
    write_font(manifest, shapes)
    write_dart(manifest)
    if "--preview" in sys.argv:
        write_preview(shapes, File(sys.argv[sys.argv.index("--preview") + 1]))
    print(f"{len(shapes)} 個のアイコンを書き出しました")
