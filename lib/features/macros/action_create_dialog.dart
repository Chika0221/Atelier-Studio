import 'package:material_ui/material_ui.dart';

import '../../app/app_icons.dart';

/// ユーザー定義アクションの ID の規則（ipc.md §4 共通事項。デーモンと同じ）。
final RegExp actionIdPattern = RegExp(r'^[a-z0-9][a-z0-9_-]{0,63}$');

/// 名前から ID の候補を作る。英数字だけが残り、空白や記号は `-` になる（日本語だけの名前なら空）。
String suggestActionId(String name) {
  final slug = name
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9_-]+'), '-')
      .replaceAll(RegExp(r'-{2,}'), '-')
      .replaceAll(RegExp(r'^[-_]+'), '');
  final cut = slug.length > 64 ? slug.substring(0, 64) : slug;
  return cut.replaceAll(RegExp(r'-+$'), '');
}

/// ダイアログで入力した、ひな形づくりの内容。
class NewActionInput {
  const NewActionInput({required this.id, required this.name, this.description});
  final String id;
  final String name;
  final String? description;
}

/// ［新規］アクションの入力ダイアログ（名前・ID・説明）。作るなら入力内容、キャンセルなら `null`。
///
/// ここでは何も書かない。作るのはデーモン（`action.create`）で、中身（スクリプトや引数）の編集はアプリの外でする。
Future<NewActionInput?> showNewActionDialog(BuildContext context, {required Iterable<String> existingIds}) =>
    showDialog<NewActionInput>(
      context: context,
      builder: (_) => _NewActionDialog(existingIds: existingIds.toSet()),
    );

class _NewActionDialog extends StatefulWidget {
  const _NewActionDialog({required this.existingIds});
  final Set<String> existingIds;

  @override
  State<_NewActionDialog> createState() => _NewActionDialogState();
}

class _NewActionDialogState extends State<_NewActionDialog> {
  final _name = TextEditingController();
  final _id = TextEditingController();
  final _description = TextEditingController();

  /// ID を自分で入力したら、名前からの候補で上書きしない。
  bool _idEdited = false;

  @override
  void dispose() {
    _name.dispose();
    _id.dispose();
    _description.dispose();
    super.dispose();
  }

  String get _idText => _id.text.trim();

  /// ID の欄に出す理由。空の間は出さない（ボタンが押せないだけ）。
  String? get _idError {
    if (_idText.isEmpty) return null;
    if (!actionIdPattern.hasMatch(_idText)) {
      return '英小文字・数字・_・- だけで、先頭は英小文字か数字にしてください（64 文字まで）';
    }
    if (widget.existingIds.contains(_idText)) {
      return 'この ID のアクションは既にあります。別の ID にしてください';
    }
    return null;
  }

  bool get _canCreate => _name.text.trim().isNotEmpty && _idText.isNotEmpty && _idError == null;

  void _submit() {
    if (!_canCreate) return;
    final desc = _description.text.trim();
    Navigator.pop(
      context,
      NewActionInput(id: _idText, name: _name.text.trim(), description: desc.isEmpty ? null : desc),
    );
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return AlertDialog(
      icon: const Icon(AppIcons.puzzle),
      title: const Text('アクションを新規作成'),
      content: SizedBox(
        width: (size.width * 0.6).clamp(300, 480).toDouble(),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('ひな形のファイル（action.atact と run.sh）を作ります。作ったあとは、フォルダを開いて編集し、承認してください。'),
              const SizedBox(height: 16),
              TextField(
                key: const ValueKey('new-action-name'),
                controller: _name,
                autofocus: true,
                maxLength: 100,
                buildCounter: _noCounter,
                decoration: const InputDecoration(labelText: '名前', border: OutlineInputBorder(), isDense: true),
                onChanged: (v) => setState(() {
                  if (!_idEdited) _id.text = suggestActionId(v);
                }),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('new-action-id'),
                controller: _id,
                maxLength: 64,
                buildCounter: _noCounter,
                style: const TextStyle(fontFamily: 'monospace'),
                decoration: InputDecoration(
                  labelText: 'ID',
                  helperText: '英小文字・数字・_・-（作ったあとは変えられません）',
                  helperMaxLines: 3,
                  errorText: _idError,
                  errorMaxLines: 3,
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
                onChanged: (v) => setState(() => _idEdited = v.isNotEmpty),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('new-action-description'),
                controller: _description,
                maxLength: 500,
                buildCounter: _noCounter,
                maxLines: 2,
                minLines: 1,
                decoration: const InputDecoration(labelText: '説明（任意）', border: OutlineInputBorder(), isDense: true),
                onChanged: (_) => setState(() {}),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('キャンセル')),
        FilledButton(
          key: const ValueKey('new-action-create'),
          onPressed: _canCreate ? _submit : null,
          child: const Text('作成'),
        ),
      ],
    );
  }
}

Widget? _noCounter(
  BuildContext context, {
  required int currentLength,
  required bool isFocused,
  required int? maxLength,
}) => null;
