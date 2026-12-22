import 'dart:convert';

import '../../core/ipc/messages.dart';

/// マクロの編集中の写し（純粋なロジック。画面・IPC を持たない）。
///
/// 変更しない（immutable）クラス。操作はすべて新しい [MacroDraft] を返す（Riverpod の state にそのまま載せられる）。
/// 最終的な検証はデーモンがする（`macro.plan`）。ここの [problems] は「保存を押す前に気づける」ための目安。
class MacroDraft {
  const MacroDraft({
    required this.id,
    required this.name,
    required this.actions,
    this.isNew = false,
    this.baseRevision,
  });

  /// 保存済みのマクロを編集し始める。
  factory MacroDraft.fromDef(MacroDef def, String revision) =>
      MacroDraft(id: def.id, name: def.name, actions: List.unmodifiable(def.actions), baseRevision: revision);

  /// 新しいマクロ。ID は既存とぶつからないものを振る。
  factory MacroDraft.blank(Iterable<String> existingIds) => MacroDraft(
    id: uniqueId('macro', existingIds),
    name: '新しいマクロ',
    actions: const [
      MacroAction(MacroAction.delay, {'ms': 100}),
    ],
    isNew: true,
  );

  /// 複製。ID は `<元の ID>-copy`（ぶつかれば `-copy-2` …）。
  factory MacroDraft.duplicate(MacroDef def, Iterable<String> existingIds) => MacroDraft(
    id: uniqueId('${def.id}-copy', existingIds),
    name: '${def.name} のコピー',
    actions: List.unmodifiable(def.actions),
    isNew: true,
  );

  final String id;
  final String name;
  final List<MacroAction> actions;

  /// まだ保存していない（create になる）。ID を変えられるのはこのときだけ（変えるのは delete + create）。
  final bool isNew;

  /// 読み込んだときの revision（update / delete の `base_revision`）。
  final String? baseRevision;

  MacroDraft _copy({String? id, String? name, List<MacroAction>? actions}) => MacroDraft(
    id: id ?? this.id,
    name: name ?? this.name,
    actions: actions == null ? this.actions : List.unmodifiable(actions),
    isNew: isNew,
    baseRevision: baseRevision,
  );

  MacroDraft withName(String name) => _copy(name: name);

  /// ID を変える（新規のときだけ）。
  MacroDraft withId(String id) => isNew ? _copy(id: id) : this;

  MacroDraft addAction(String type) => _copy(actions: [...actions, defaultAction(type)]);

  MacroDraft replaceAction(int index, MacroAction action) {
    if (index < 0 || index >= actions.length) return this;
    return _copy(actions: [...actions]..[index] = action);
  }

  MacroDraft removeAction(int index) {
    if (index < 0 || index >= actions.length) return this;
    return _copy(actions: [...actions]..removeAt(index));
  }

  /// 並べ替え。`newIndex` は移動した後の位置（`ReorderableListView.onReorderItem` と同じ意味）。
  MacroDraft moveAction(int oldIndex, int newIndex) {
    if (oldIndex < 0 || oldIndex >= actions.length) return this;
    final to = newIndex.clamp(0, actions.length - 1);
    if (to == oldIndex) return this;
    final list = [...actions];
    final a = list.removeAt(oldIndex);
    list.insert(to, a);
    return _copy(actions: list);
  }

  MacroDef toDef() => MacroDef(id: id, name: name.trim(), actions: actions);

  /// 保存済みの内容から変わったか。
  bool differsFrom(MacroDef? original) =>
      original == null || jsonEncode(toDef().toJson()) != jsonEncode(original.toJson());

  /// 保存前に気づける問題（空なら保存できそう）。
  List<String> problems() {
    final out = <String>[];
    if (!isValidMacroId(id)) out.add('ID は英小文字・数字・_・- の 64 文字以内（先頭は英小文字か数字）にしてください');
    if (name.trim().isEmpty) out.add('名前を入れてください');
    if (actions.isEmpty) out.add('アクションを1つ以上足してください');
    for (var i = 0; i < actions.length; i++) {
      final p = actions[i].type == MacroAction.callMacro && actions[i].str('macro') == id
          ? '自分自身は呼び出せません'
          : actionProblem(actions[i]);
      if (p != null) out.add('${i + 1} 番目（${actionLabel(actions[i].type)}）: $p');
    }
    return out;
  }
}

/// アクション1個の問題（無ければ null）。
String? actionProblem(MacroAction a) {
  bool blank(String key) => (a.str(key) ?? '').trim().isEmpty;
  switch (a.type) {
    case MacroAction.sendKeys:
      final keys = (a['keys'] as List?) ?? const [];
      if (keys.isEmpty) return 'キーを入れてください（例: LCTL + C）';
      if (keys.length > 8) return 'キーは 8 個までです';
    case MacroAction.pasteText:
      final body = a.str('text') ?? '';
      if (body.isEmpty) return '貼り付けるテキストを入れてください';
      if (a['expand'] == true) return placeholderProblem(body);
    case MacroAction.openUrl:
      return urlProblem(a.str('url') ?? '');
    case MacroAction.media:
      if (!MediaCommand.all.contains(a.str('command'))) return '操作を選んでください';
    case MacroAction.callMacro:
      if (blank('macro')) return '呼び出すマクロを選んでください';
    case MacroAction.openApp:
      if (blank('app')) return 'アプリを入れてください';
    case MacroAction.runCommand || MacroAction.transformPaste:
      if (blank('command')) return 'コマンドを入れてください';
    case MacroAction.delay:
      final ms = a.integer('ms');
      if (ms == null || ms < 0 || ms > 600000) return '待ち時間は 0〜600000 ms にしてください';
    case MacroAction.notify:
      if (blank('text')) return '通知の文言を入れてください';
    case MacroAction.custom:
      if (blank('action')) return 'ユーザー定義アクションを選んでください';
  }
  return null;
}

/// `paste_text` の差し込み（`expand: true`）で使える名前と説明。
const Map<String, String> placeholders = {
  '{date}': '日付（YYYY-MM-DD）',
  '{time}': '時刻（HH:MM）',
  '{datetime}': '日付と時刻',
  '{clipboard}': 'クリップボードのテキスト',
};

/// 差し込みの書き方の問題（無ければ null）。`{{` / `}}` は波かっこそのもの。
String? placeholderProblem(String text) {
  for (final m in RegExp(r'\{\{|\}\}|\{[^{}]*\}|[{}]').allMatches(text)) {
    final t = m[0]!;
    if (t == '{{' || t == '}}' || placeholders.containsKey(t)) continue;
    return t.length > 1
        ? '知らない差し込みです: $t（波かっこそのものは {{ }}）'
        : '対になっていない波かっこがあります（波かっこそのものは {{ }}）';
  }
  return null;
}

/// `open_url` の URL の問題（無ければ null）。
String? urlProblem(String url) {
  if (url.isEmpty) return 'URL を入れてください';
  if (utf8.encode(url).length > 4096) return 'URL が長すぎます';
  if (RegExp(r'[\s\x00-\x1f\x7f]').hasMatch(url)) return 'URL に空白は入れられません（空白は %20）';
  final ok = RegExp(r'^(https?://[^/?#].*|mailto:.+)$', caseSensitive: false).hasMatch(url);
  return ok ? null : 'http:// / https:// / mailto: で始まる URL にしてください';
}

/// `media` の操作の表示名。
String mediaLabel(String command) => switch (command) {
  MediaCommand.playPause => '再生 / 一時停止',
  MediaCommand.next => '次の曲',
  MediaCommand.previous => '前の曲',
  MediaCommand.volumeUp => '音量を上げる',
  MediaCommand.volumeDown => '音量を下げる',
  MediaCommand.mute => 'ミュート切り替え',
  _ => command,
};

/// type ごとの初期値。
MacroAction defaultAction(String type) => switch (type) {
  MacroAction.sendKeys => const MacroAction(MacroAction.sendKeys, {'keys': <String>[]}),
  MacroAction.pasteText => const MacroAction(MacroAction.pasteText, {'text': ''}),
  MacroAction.openApp => const MacroAction(MacroAction.openApp, {'app': ''}),
  MacroAction.runCommand => const MacroAction(MacroAction.runCommand, {'command': ''}),
  MacroAction.transformPaste => const MacroAction(MacroAction.transformPaste, {'command': ''}),
  MacroAction.delay => const MacroAction(MacroAction.delay, {'ms': 100}),
  MacroAction.notify => const MacroAction(MacroAction.notify, {'text': ''}),
  MacroAction.custom => const MacroAction(MacroAction.custom, {'action': ''}),
  MacroAction.openUrl => const MacroAction(MacroAction.openUrl, {'url': ''}),
  MacroAction.media => const MacroAction(MacroAction.media, {'command': MediaCommand.playPause}),
  MacroAction.callMacro => const MacroAction(MacroAction.callMacro, {'macro': ''}),
  _ => MacroAction(type),
};

/// type の表示名。
String actionLabel(String type) => switch (type) {
  MacroAction.sendKeys => 'キー送信',
  MacroAction.pasteText => 'テキスト入力',
  MacroAction.openApp => 'アプリ起動',
  MacroAction.runCommand => 'コマンド実行',
  MacroAction.transformPaste => '変換して貼り付け',
  MacroAction.delay => '待機',
  MacroAction.notify => '通知',
  MacroAction.custom => 'ユーザー定義',
  MacroAction.openUrl => 'URL を開く',
  MacroAction.media => 'メディア・音量',
  MacroAction.callMacro => 'マクロ呼び出し',
  _ => type,
};

final _idPattern = RegExp(r'^[a-z0-9][a-z0-9_-]{0,63}$');

bool isValidMacroId(String id) => _idPattern.hasMatch(id);

/// `base` が既存とぶつかれば `base-2`、`base-3` … を返す。
String uniqueId(String base, Iterable<String> existing) {
  final taken = existing.toSet();
  if (!taken.contains(base)) return base;
  for (var n = 2; ; n++) {
    final c = '$base-$n';
    if (!taken.contains(c)) return c;
  }
}

/// 「LCTL + C」「lctl, c」などをキー名の並びにする（大文字にそろえる）。
List<String> parseKeys(String text) =>
    text.split(RegExp(r'[+,\s]+')).map((s) => s.trim().toUpperCase()).where((s) => s.isNotEmpty).toList();

String formatKeys(List<Object?> keys) => keys.join(' + ');

/// ユーザー定義アクションの引数の入力（文字列）を、型に合わせた値にする。読めなければ null。
Object? paramValueFromText(ParamDef p, String text) {
  final t = text.trim();
  if (t.isEmpty) return null;
  return switch (p.type) {
    ParamType.number => num.tryParse(t),
    ParamType.boolean => t == 'true' ? true : (t == 'false' ? false : null),
    _ => text,
  };
}

// ---------------------------------------------------------------------------
// 行単位の差分（承認ダイアログで before → after を見せる）
// ---------------------------------------------------------------------------

enum DiffKind { same, added, removed }

class DiffLine {
  const DiffLine(this.kind, this.text);
  final DiffKind kind;
  final String text;

  @override
  bool operator ==(Object other) => other is DiffLine && other.kind == kind && other.text == text;
  @override
  int get hashCode => Object.hash(kind, text);
  @override
  String toString() =>
      '${switch (kind) {
        DiffKind.same => ' ',
        DiffKind.added => '+',
        DiffKind.removed => '-',
      }}$text';
}

/// 最長共通部分列（LCS）で行の差分を取る。マクロのファイルは小さいので O(n·m) で足りる。
List<DiffLine> lineDiff(String before, String after) {
  List<String> split(String s) {
    final lines = s.split('\n');
    if (lines.isNotEmpty && lines.last.isEmpty) lines.removeLast();
    return lines;
  }

  final a = split(before), b = split(after);
  final n = a.length, m = b.length;
  // lcs[i][j] = a[i..] と b[j..] の LCS の長さ
  final lcs = List.generate(n + 1, (_) => List<int>.filled(m + 1, 0));
  for (var i = n - 1; i >= 0; i--) {
    for (var j = m - 1; j >= 0; j--) {
      lcs[i][j] = a[i] == b[j]
          ? lcs[i + 1][j + 1] + 1
          : (lcs[i + 1][j] >= lcs[i][j + 1] ? lcs[i + 1][j] : lcs[i][j + 1]);
    }
  }
  final out = <DiffLine>[];
  var i = 0, j = 0;
  while (i < n && j < m) {
    if (a[i] == b[j]) {
      out.add(DiffLine(DiffKind.same, a[i]));
      i++;
      j++;
    } else if (lcs[i + 1][j] >= lcs[i][j + 1]) {
      out.add(DiffLine(DiffKind.removed, a[i++]));
    } else {
      out.add(DiffLine(DiffKind.added, b[j++]));
    }
  }
  while (i < n) {
    out.add(DiffLine(DiffKind.removed, a[i++]));
  }
  while (j < m) {
    out.add(DiffLine(DiffKind.added, b[j++]));
  }
  return out;
}
