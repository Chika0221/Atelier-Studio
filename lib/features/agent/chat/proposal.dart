// 会話の中で扱う承認待ちと、配列図に重ねて見せられる提案。
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../core/ipc/messages.dart';
import '../../../data/keyboard_repository.dart';
import '../agent_controller.dart';
import 'chat_controller.dart';

/// キーマップの提案か（今つながっているキーボードで、変わるキーが分かる）。
bool _isKeymapProposal(Pending p, String? uid) => p.changes.isNotEmpty && p.keyboardUid == uid;

/// 配列図に重ねて見せる提案。いちばん古い承認待ちから順に扱う。無ければ `null`。
final keymapProposalProvider = Provider<Pending?>((ref) {
  final uid = ref.watch(keyboardStatusProvider.select((s) => s?.keyboard?.keyboardUid));
  final pending = ref.watch(agentControllerProvider.select((s) => s.pending));
  for (final item in pending) {
    if (_isKeymapProposal(item.pending, uid)) return item.pending;
  }
  return null;
});

/// 会話のパネルに出す承認待ち。提案があればそれ、無ければいちばん古いもの。
final chatPendingProvider = Provider<PendingItem?>((ref) {
  final proposal = ref.watch(keymapProposalProvider);
  final pending = ref.watch(agentControllerProvider.select((s) => s.pending));
  for (final item in pending) {
    if (item.pending.id == proposal?.id) return item;
  }
  return pending.firstOrNull;
});

/// 提案の一覧で押して、配列図で見ている変更。
typedef ProposalFocus = ({String id, int layer, int row, int col});

/// 見るだけの印なので、下書き・キーの選択・承認には触れない。
/// 提案が替わる・片付く・チャットを閉じると作り直して消える。
class ProposalFocusNotifier extends Notifier<ProposalFocus?> {
  @override
  ProposalFocus? build() {
    ref.watch(keymapProposalProvider.select((p) => p?.id));
    ref.watch(chatPanelOpenProvider);
    return null;
  }

  void show(ProposalFocus focus) => state = focus;
}

final proposalFocusProvider = NotifierProvider.autoDispose<ProposalFocusNotifier, ProposalFocus?>(
  ProposalFocusNotifier.new,
);
