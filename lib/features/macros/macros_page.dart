import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/ipc/messages.dart';
import '../../data/bundle_files.dart';
import '../../data/daemon_connection.dart';
import '../home/connection_status.dart';
import 'action_create_dialog.dart';
import 'approval_dialogs.dart';
import 'bundle_dialogs.dart';
import 'macro_draft.dart';
import 'macros_controller.dart';
import 'widgets/action_form.dart';

/// ④ マクロ画面: マクロの一覧と編集、ユーザー定義アクションの一覧と承認（上位仕様 7.3.3）。
///
/// 承認ダイアログは、承認済みでないマクロの保存・削除・ユーザー定義アクションの承認で出す（全文は［詳細を見る］で確認できる）。
/// 新規と承認済みマクロを自分で編集した保存は、［保存］操作自体を承認とみなしてダイアログなしで plan → apply する。
/// キーボードが繋がっていなくても使える（マクロは PC 側で動くため）。デーモンにだけ繋がっていればよい。
class MacrosPage extends ConsumerWidget {
  const MacrosPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final conn = ref.watch(daemonConnectionProvider);
    return switch (conn.phase) {
      DaemonPhase.connected => const _MacrosBody(),
      DaemonPhase.connecting => const StatusMessage(icon: Icons.hub_rounded, title: 'デーモンに接続しています…', loading: true),
      _ => StatusMessage(
        icon: Icons.power_off_rounded,
        title: 'デーモンに繋がっていません',
        message: conn.message,
        action: FilledButton.tonalIcon(
          onPressed: () => ref.read(daemonConnectionProvider.notifier).retry(),
          icon: const Icon(Icons.refresh_rounded),
          label: const Text('再試行'),
        ),
      ),
    };
  }
}

enum _Tab { macros, actions }

/// 一覧の上のメニュー（インポート・エクスポート）。
enum _BundleMenu { import, exportMacro, exportAction }

void _noop() {}

/// 下部のボタン行を文字つきで並べられる最小の幅。これより狭いときは複製・削除をアイコンにする。
const double _wideButtonRowWidth = 540;

class _MacrosBody extends ConsumerStatefulWidget {
  const _MacrosBody();

  @override
  ConsumerState<_MacrosBody> createState() => _MacrosBodyState();
}

class _MacrosBodyState extends ConsumerState<_MacrosBody> {
  _Tab _tab = _Tab.macros;

  MacrosController get _ctrl => ref.read(macrosControllerProvider.notifier);

  void _show(MacroOutcome? o) {
    if (o == null || !mounted) return;
    final scheme = Theme.of(context).colorScheme;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(
          children: [
            Icon(o.ok ? Icons.check_circle_rounded : Icons.error_rounded, color: scheme.inversePrimary),
            const SizedBox(width: 12),
            Expanded(child: Text(o.message)),
          ],
        ),
        // 作ったアクションなど、結果から開くフォルダがあるときは、トーストからそのまま開ける
        action: o.folder == null
            ? null
            : SnackBarAction(label: 'フォルダを開く', onPressed: () => unawaited(_openFolder(o.folder))),
      ),
    );
  }

  Future<void> _openFolder(String? dir) async => _show(await _ctrl.openFolder(dir));

  /// 名前・ID・説明を入力 → デーモンがひな形を作る（未承認）→ そのアクションを選んで、編集と承認を促すトーストを出す。
  Future<void> _newAction() async {
    final existing = ref.read(macrosControllerProvider).actions.map((a) => a.id);
    final input = await showNewActionDialog(context, existingIds: existing);
    if (input == null || !mounted) return;
    final o = await _ctrl.createAction(id: input.id, name: input.name, description: input.description);
    if (!mounted) return;
    if (o.ok) setState(() => _tab = _Tab.actions);
    _show(o);
  }

  /// 編集中の変更がある状態から別のマクロへ移る。確認はせず、［元に戻す］付きのトーストで直前の編集に戻せる。
  ///
  /// [go] が `false`（開けなかった）を返したときは、編集を残したままトーストも出さない。
  Future<void> _leaveEditor(String what, Future<bool> Function() go) async {
    final snapshot = _ctrl.snapshotEditor();
    final messenger = ScaffoldMessenger.of(context);
    final container = ProviderScope.containerOf(context);
    final name = snapshot?.draft.name.trim() ?? '';
    final label = name.isEmpty ? snapshot?.draft.id ?? '' : name;
    if (!await go() || snapshot == null) return;
    final replacedBy = container.read(macrosControllerProvider).draft;
    final ctrl = container.read(macrosControllerProvider.notifier);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text('「$label」の未保存の変更を破棄して$whatました'),
        action: SnackBarAction(
          label: '元に戻す',
          onPressed: () {
            final failure = ctrl.restoreEditor(snapshot, replacedBy: replacedBy);
            if (failure != null) messenger.showSnackBar(SnackBar(content: Text(failure)));
          },
        ),
      ),
    );
  }

  Future<void> _open(String id) => _leaveEditor('別のマクロを開き', () async {
    final o = await _ctrl.openMacro(id);
    _show(o);
    return o == null;
  });

  Future<void> _new() => _leaveEditor('新しいマクロを作り', () async {
    _ctrl.newMacro();
    return true;
  });

  Future<void> _duplicate() => _leaveEditor('複製を作り', () async {
    _ctrl.duplicate();
    return true;
  });

  /// plan → （必要なら承認ダイアログ）→ apply。ダイアログの要否は plan を始める前に下書きの状態から決める。
  /// [needsDialog] が false なら［保存］操作自体を承認とみなす。
  Future<void> _runMacroPlan(Future<MacroPlanResult> Function() plan, {required bool needsDialog}) async {
    if (ref.read(macrosControllerProvider).busy) return;
    _ctrl.setBusy(true);
    try {
      final MacroPlanResult p;
      try {
        p = await plan();
      } on IpcError catch (e) {
        if (e.code == IpcError.conflict) await _ctrl.refresh();
        _show(MacroOutcome(ok: false, message: explainMacroError(e)));
        return;
      }
      if (needsDialog && (!mounted || !await confirmMacroPlan(context, p))) return;
      if (!mounted) return;
      _show(await _ctrl.applyPlan(p));
    } finally {
      if (mounted) _ctrl.setBusy(false);
    }
  }

  Future<void> _runActionPlan(String op, String id) async {
    final ActionPlanResult p;
    try {
      p = await _ctrl.planAction(op, id);
    } on IpcError catch (e) {
      _show(MacroOutcome(ok: false, message: explainMacroError(e)));
      return;
    }
    if (!mounted || !await confirmActionPlan(context, p)) return;
    _show(await _ctrl.applyActionPlan(p));
  }

  Future<void> _test(String id) async => _show(await _ctrl.test(id));

  /// `.atpack` を選ぶ → デーモンが検証 → 確認画面（ID の重なりの選択）→ 取り込む。
  Future<void> _import() async {
    final PackPreview? preview;
    try {
      preview = await _ctrl.pickPack();
    } on BundleFileException catch (e) {
      _show(MacroOutcome(ok: false, message: e.message));
      return;
    }
    if (preview == null || !mounted) return;
    final resolutions = await confirmImport(context, preview);
    if (resolutions == null || !mounted) return;
    _show(await _ctrl.importPack(preview, resolutions));
  }

  /// 保存済みのマクロ・アクションを `.atpack` に書き出す。
  Future<void> _export(String kind, String id, {bool hasUnsavedChanges = false}) async =>
      _show(await _ctrl.exportBundle(kind, id, hasUnsavedChanges: hasUnsavedChanges));

  void _onBundleMenu(_BundleMenu m, MacrosState st) {
    switch (m) {
      case _BundleMenu.import:
        unawaited(_import());
      case _BundleMenu.exportMacro:
        final o = st.original;
        if (o != null) unawaited(_export(BundleKind.macro, o.id, hasUnsavedChanges: st.dirty));
      case _BundleMenu.exportAction:
        final id = st.selectedActionId;
        if (id != null) unawaited(_export(BundleKind.action, id));
    }
  }

  @override
  Widget build(BuildContext context) {
    // この画面のテスト以外で実行されたマクロ（キーボードから等）の結果も知らせる
    ref.listen(macrosControllerProvider.select((s) => s.resultSeq), (_, _) {
      final r = ref.read(macrosControllerProvider).externalResult;
      if (r == null) return;
      _show(
        MacroOutcome(
          ok: r.ok,
          message: r.ok ? 'マクロ ${r.id} を実行しました' : 'マクロ ${r.id} が失敗しました: ${r.message ?? r.errorCode ?? ''}',
        ),
      );
    });
    final st = ref.watch(macrosControllerProvider);
    final text = Theme.of(context).textTheme;

    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 0, 16, 16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 300,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(child: Text('マクロ', style: text.headlineSmall)),
                    // インポート・エクスポートはメニューにまとめて、狭いウィンドウでもボタン行が溢れないようにする
                    PopupMenuButton<_BundleMenu>(
                      key: const ValueKey('bundle-menu'),
                      tooltip: 'インポート・エクスポート',
                      enabled: !st.busy,
                      onSelected: (m) => _onBundleMenu(m, st),
                      itemBuilder: (_) => [
                        const PopupMenuItem(
                          key: ValueKey('bundle-import'),
                          value: _BundleMenu.import,
                          child: ListTile(
                            leading: Icon(Icons.file_download_rounded),
                            title: Text('インポート…'),
                            subtitle: Text('.atpack からマクロ・アクションを取り込む'),
                            dense: true,
                          ),
                        ),
                        PopupMenuItem(
                          key: const ValueKey('bundle-export-macro'),
                          value: _BundleMenu.exportMacro,
                          enabled: st.original != null,
                          child: ListTile(
                            leading: const Icon(Icons.file_upload_rounded),
                            title: const Text('開いているマクロを書き出す…'),
                            subtitle: Text(
                              st.original == null ? '保存済みのマクロを開くと書き出せます' : '呼び出すアクション・マクロも同梱。$exportNotice',
                            ),
                            dense: true,
                            enabled: st.original != null,
                          ),
                        ),
                        PopupMenuItem(
                          key: const ValueKey('bundle-export-action'),
                          value: _BundleMenu.exportAction,
                          enabled: st.selectedAction != null && st.selectedAction!.status != ApprovalStatus.invalid,
                          child: ListTile(
                            leading: const Icon(Icons.file_upload_rounded),
                            title: const Text('選んでいるアクションを書き出す…'),
                            subtitle: Text(st.selectedAction == null ? 'アクションタブで選ぶと書き出せます' : exportNotice),
                            dense: true,
                            enabled: st.selectedAction != null && st.selectedAction!.status != ApprovalStatus.invalid,
                          ),
                        ),
                      ],
                      child: const IgnorePointer(
                        child: IconButton.filledTonal(onPressed: _noop, icon: Icon(Icons.import_export_rounded)),
                      ),
                    ),
                    const SizedBox(width: 4),
                    IconButton.filledTonal(
                      tooltip: '読み直す',
                      onPressed: st.loading ? null : _ctrl.refresh,
                      icon: const Icon(Icons.refresh_rounded),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                SegmentedButton<_Tab>(
                  segments: const [
                    ButtonSegment(value: _Tab.macros, label: Text('マクロ'), icon: Icon(Icons.bolt_rounded)),
                    ButtonSegment(value: _Tab.actions, label: Text('アクション'), icon: Icon(Icons.extension_rounded)),
                  ],
                  selected: {_tab},
                  onSelectionChanged: (s) {
                    setState(() => _tab = s.first);
                    // フォルダで編集した内容を出すため、アクションのタブを開くたびに読み直す
                    if (s.first == _Tab.actions) unawaited(_ctrl.reloadActions());
                  },
                ),
                const SizedBox(height: 12),
                Expanded(
                  child: Card(
                    child: _tab == _Tab.macros
                        ? _MacroList(state: st, onOpen: _open, onNew: _new)
                        : _ActionList(
                            state: st,
                            onSelect: (id) async => _show(await _ctrl.selectAction(id)),
                            onNew: _newAction,
                          ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: _tab == _Tab.macros
                ? (st.draft == null
                      ? _Hint(
                          icon: Icons.bolt_rounded,
                          title: 'マクロを選ぶか、［追加］で作ってください',
                          message:
                              'キーやモジュールの操作子から、PC 側で一連の操作（アクション列）を実行します。\n'
                              '承認されていない（または外で変更された）マクロを保存するときは、承認ダイアログで内容を確かめます。',
                          error: st.error,
                        )
                      : _MacroEditor(
                          state: st,
                          onSave: () => _runMacroPlan(_ctrl.planSave, needsDialog: st.needsApprovalDialog),
                          onDelete: () => _runMacroPlan(_ctrl.planDelete, needsDialog: true),
                          onTest: _test,
                          onDuplicate: _duplicate,
                        ))
                : (st.selectedAction == null
                      ? const _Hint(
                          icon: Icons.extension_rounded,
                          title: 'ユーザー定義アクションを選んでください',
                          message:
                              '［新規］でひな形を作るか、<設定>/actions/<id>/ に action.atact とスクリプトを置くと、ここに出ます。\n'
                              '承認するまで（ファイルを変えたら承認し直すまで）実行されません。',
                        )
                      : _ActionPanel(
                          action: st.selectedAction!,
                          busy: st.busy,
                          onApprove: () => _runActionPlan(ActionOp.approve, st.selectedAction!.id),
                          onRemove: () => _runActionPlan(ActionOp.remove, st.selectedAction!.id),
                          onOpenFolder: () => _openFolder(st.selectedAction!.dir),
                        )),
          ),
        ],
      ),
    );
  }
}

class _Hint extends StatelessWidget {
  const _Hint({required this.icon, required this.title, required this.message, this.error});
  final IconData icon;
  final String title;
  final String message;
  final String? error;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      color: scheme.surfaceContainerLow,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 40, color: scheme.primary),
              const SizedBox(height: 12),
              Text(title, style: Theme.of(context).textTheme.titleMedium, textAlign: TextAlign.center),
              const SizedBox(height: 4),
              Text(
                message,
                style: TextStyle(color: scheme.onSurfaceVariant),
                textAlign: TextAlign.center,
              ),
              if (error != null) ...[
                const SizedBox(height: 12),
                Text(
                  error!,
                  style: TextStyle(color: scheme.error),
                  textAlign: TextAlign.center,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _MacroList extends StatelessWidget {
  const _MacroList({required this.state, required this.onOpen, required this.onNew});
  final MacrosState state;
  final ValueChanged<String> onOpen;
  final VoidCallback onNew;

  @override
  Widget build(BuildContext context) {
    final selected = state.draft != null && !state.draft!.isNew ? state.draft!.id : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
          child: FilledButton.tonalIcon(onPressed: onNew, icon: const Icon(Icons.add_rounded), label: const Text('追加')),
        ),
        if (state.loading && state.macros.isEmpty) const LinearProgressIndicator(),
        Expanded(
          child: state.macros.isEmpty
              ? const Center(child: Text('マクロはまだありません'))
              : ListView(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  children: [
                    for (final m in state.macros)
                      ListTile(
                        selected: m.id == selected,
                        title: Text(m.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(
                          m.status == ApprovalStatus.invalid
                              ? '${m.id}・${m.message ?? ''}'
                              : '${m.id}・${m.actionCount} 個',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: m.status == ApprovalStatus.approved ? null : StatusChip(status: m.status),
                        onTap: () => onOpen(m.id),
                      ),
                  ],
                ),
        ),
      ],
    );
  }
}

class _ActionList extends StatelessWidget {
  const _ActionList({required this.state, required this.onSelect, required this.onNew});
  final MacrosState state;
  final ValueChanged<String> onSelect;
  final VoidCallback onNew;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
          child: FilledButton.tonalIcon(
            key: const ValueKey('action-new'),
            onPressed: state.busy ? null : onNew,
            icon: const Icon(Icons.add_rounded),
            label: const Text('新規'),
          ),
        ),
        Expanded(
          child: state.actions.isEmpty
              ? const Center(
                  child: Padding(padding: EdgeInsets.all(16), child: Text('ユーザー定義アクションはありません')),
                )
              : ListView(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  children: [
                    for (final a in state.actions)
                      ListTile(
                        selected: a.id == state.selectedActionId,
                        title: Text(a.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(a.id, maxLines: 1, overflow: TextOverflow.ellipsis),
                        trailing: StatusChip(status: a.status),
                        onTap: () => onSelect(a.id),
                      ),
                  ],
                ),
        ),
      ],
    );
  }
}

/// マクロの編集。
class _MacroEditor extends ConsumerWidget {
  const _MacroEditor({
    required this.state,
    required this.onSave,
    required this.onDelete,
    required this.onTest,
    required this.onDuplicate,
  });

  final MacrosState state;
  final VoidCallback onSave;
  final VoidCallback onDelete;
  final ValueChanged<String> onTest;
  final VoidCallback onDuplicate;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final ctrl = ref.read(macrosControllerProvider.notifier);
    final d = state.draft!;
    final problems = d.problems();
    final dirty = state.dirty;
    final enabled = !state.busy;
    final testing = state.testing.contains(d.id);
    final canTest = !d.isNew && !dirty && state.originalStatus == ApprovalStatus.approved && !testing;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  flex: 3,
                  child: SyncedTextField(
                    key: ValueKey('name-${d.isNew}-${d.baseRevision}'),
                    value: d.name,
                    label: '名前',
                    enabled: enabled,
                    onChanged: (v) => ctrl.updateDraft(d.withName(v)),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  flex: 2,
                  child: SyncedTextField(
                    key: ValueKey('id-${d.isNew}-${d.baseRevision}'),
                    value: d.id,
                    label: 'ID',
                    helper: d.isNew ? '英小文字・数字・_・-（保存後は変えられません）' : null,
                    monospace: true,
                    enabled: enabled && d.isNew,
                    onChanged: (v) => ctrl.updateDraft(d.withId(v.trim())),
                  ),
                ),
                const SizedBox(width: 12),
                IconButton(tooltip: '閉じる', onPressed: ctrl.closeEditor, icon: const Icon(Icons.close_rounded)),
              ],
            ),
            if (state.originalStatus != null && state.originalStatus != ApprovalStatus.approved)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Row(
                  children: [
                    StatusChip(status: state.originalStatus!),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(switch (state.originalStatus) {
                        ApprovalStatus.modified => '承認後にファイルが直接書き換えられています。実行されません。内容を確かめて保存（承認）し直してください',
                        _ => '承認されていないファイルです。実行されません。内容を確かめて保存（承認）してください',
                      }, style: text.bodySmall?.copyWith(color: scheme.error)),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 16),
            Row(
              children: [
                Text('アクション（上から順に実行）', style: text.titleSmall),
                const Spacer(),
                PopupMenuButton<String>(
                  enabled: enabled && d.actions.length < 100,
                  tooltip: 'アクションを追加',
                  onSelected: (type) {
                    ctrl.updateDraft(d.addAction(type));
                    if (type == MacroAction.custom) ctrl.refresh();
                  },
                  itemBuilder: (_) => [
                    for (final t in MacroAction.types)
                      PopupMenuItem(
                        value: t,
                        child: ListTile(
                          leading: Icon(actionIcon(t)),
                          title: Text(actionLabel(t)),
                          subtitle: Text(t),
                          dense: true,
                        ),
                      ),
                  ],
                  child: IgnorePointer(
                    child: FilledButton.tonalIcon(
                      onPressed: enabled ? () {} : null,
                      icon: const Icon(Icons.add_rounded),
                      label: const Text('アクションを追加'),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Expanded(
              child: ReorderableListView.builder(
                buildDefaultDragHandles: false,
                itemCount: d.actions.length,
                onReorderItem: (from, to) => ctrl.updateDraft(d.moveAction(from, to)),
                itemBuilder: (context, i) => ActionCard(
                  key: ValueKey('action-$i'),
                  index: i,
                  action: d.actions[i],
                  enabled: enabled,
                  customActions: state.actions,
                  macros: state.macros,
                  selfId: d.id,
                  actionDetails: state.actionDetails,
                  onChanged: (a) => ctrl.updateDraft(ref.read(macrosControllerProvider).draft!.replaceAction(i, a)),
                  onRemove: () => ctrl.updateDraft(d.removeAction(i)),
                  onPickCustom: ctrl.ensureActionDetail,
                ),
              ),
            ),
            const SizedBox(height: 12),
            if (problems.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(problems.first, style: text.bodySmall?.copyWith(color: scheme.error)),
              ),
            // 狭いとき（最小ウィンドウ 880x640 など）は、複製・削除を Tooltip 付きのアイコンにして、
            // 右の操作は収まらなければ折り返す。文字の切れや操作の消失を出さない
            LayoutBuilder(
              builder: (context, box) {
                final compact = box.maxWidth < _wideButtonRowWidth;
                final duplicate = state.original == null
                    ? null
                    : compact
                    ? IconButton(
                        tooltip: '複製',
                        onPressed: enabled ? onDuplicate : null,
                        icon: const Icon(Icons.copy_rounded),
                      )
                    : TextButton.icon(
                        onPressed: enabled ? onDuplicate : null,
                        icon: const Icon(Icons.copy_rounded),
                        label: const Text('複製'),
                      );
                final delete = d.isNew
                    ? null
                    : compact
                    ? IconButton(
                        tooltip: '削除',
                        onPressed: enabled ? onDelete : null,
                        icon: const Icon(Icons.delete_outline_rounded),
                      )
                    : TextButton.icon(
                        onPressed: enabled ? onDelete : null,
                        icon: const Icon(Icons.delete_outline_rounded),
                        label: const Text('削除'),
                      );
                final main = <Widget>[
                  Tooltip(
                    message: dirty ? '保存してから実行できます' : '今すぐ1回実行します',
                    child: OutlinedButton.icon(
                      onPressed: canTest ? () => onTest(d.id) : null,
                      icon: testing
                          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.play_arrow_rounded),
                      label: const Text('テスト実行'),
                    ),
                  ),
                  if (!d.isNew)
                    TextButton(onPressed: enabled && dirty ? ctrl.revert : null, child: const Text('元に戻す')),
                  FilledButton.icon(
                    onPressed: enabled && (dirty || state.originalStatus != ApprovalStatus.approved) && problems.isEmpty
                        ? onSave
                        : null,
                    icon: const Icon(Icons.save_rounded),
                    label: const Text('保存'),
                  ),
                ];
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    ?duplicate,
                    ?delete,
                    Expanded(
                      child: Wrap(
                        alignment: WrapAlignment.end,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: compact ? 4 : 8,
                        runSpacing: 4,
                        children: main,
                      ),
                    ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// ユーザー定義アクションの詳細（全ファイル）と承認・削除。
class _ActionPanel extends StatelessWidget {
  const _ActionPanel({
    required this.action,
    required this.busy,
    required this.onApprove,
    required this.onRemove,
    required this.onOpenFolder,
  });
  final ActionDetail action;
  final bool busy;
  final VoidCallback onApprove;
  final VoidCallback onRemove;
  final VoidCallback onOpenFolder;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final a = action;
    final canApprove = !busy && a.status != ApprovalStatus.invalid && a.status != ApprovalStatus.approved;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(child: Text(a.name, style: text.titleLarge)),
                StatusChip(status: a.status),
              ],
            ),
            const SizedBox(height: 4),
            SelectableText(
              [a.id, if (a.hash != null) 'ハッシュ ${a.hash!.substring(0, 12)}…'].join('・'),
              style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant, fontFamily: 'monospace'),
            ),
            if (a.description != null) ...[const SizedBox(height: 8), Text(a.description!)],
            if (a.message != null) ...[
              const SizedBox(height: 8),
              Text(a.message!, style: text.bodySmall?.copyWith(color: scheme.error)),
            ],
            const SizedBox(height: 12),
            Expanded(
              child: ListView(
                children: [
                  if (a.params.isNotEmpty) ...[
                    Text('引数（スクリプトには環境変数 ATELIER_ARG_<名前> で渡ります）', style: text.titleSmall),
                    const SizedBox(height: 4),
                    for (final p in a.params)
                      Text(
                        '・${p.name}: ${p.type}${p.required ? '（必須）' : ''}'
                        '${p.defaultValue != null ? '・既定 ${p.defaultValue}' : ''}'
                        '${p.choices != null ? '・${p.choices!.join(' / ')}' : ''}'
                        '${p.description != null ? '  ${p.description}' : ''}',
                      ),
                    const SizedBox(height: 12),
                  ],
                  if (a.changedFiles.isNotEmpty) ...[
                    Text('前回の承認から変わったファイル', style: text.titleSmall?.copyWith(color: scheme.error)),
                    const SizedBox(height: 4),
                    for (final c in a.changedFiles) Text('・${c.change}: ${c.path}'),
                    const SizedBox(height: 12),
                  ],
                  Text('ファイル', style: text.titleSmall),
                  const SizedBox(height: 8),
                  ActionFiles(action: a),
                ],
              ),
            ),
            const SizedBox(height: 12),
            // 狭いとき（最小ウィンドウ 880x640 など）は、収まらない操作を折り返す
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                TextButton.icon(
                  onPressed: busy ? null : onRemove,
                  icon: const Icon(Icons.delete_outline_rounded),
                  label: const Text('削除'),
                ),
                Expanded(
                  child: Wrap(
                    alignment: WrapAlignment.end,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      OutlinedButton.icon(
                        key: const ValueKey('action-open-folder'),
                        onPressed: onOpenFolder,
                        icon: const Icon(Icons.folder_open_rounded),
                        label: const Text('フォルダを開く'),
                      ),
                      FilledButton.icon(
                        onPressed: canApprove ? onApprove : null,
                        icon: const Icon(Icons.verified_user_rounded),
                        label: Text(a.status == ApprovalStatus.modified ? '再承認' : '承認'),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
