// チャットの会話と、`claude` のプロセスの状態。アプリが起動している間は保持する（パネルを閉じても消さない）。
import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';

import 'claude_events.dart';
import 'claude_launch.dart';
import 'claude_process.dart';

typedef ClaudePrepare = Future<ClaudeLaunch> Function({String? resume});

/// 起動の準備と起動（テストで差し替える）。
final claudePrepareProvider = Provider<ClaudePrepare>((ref) => prepareClaudeLaunch);
final claudeLauncherProvider = Provider<ClaudeLauncher>((ref) => SystemClaudeProcess.start);

/// パネルを開いているか。
class ChatPanelOpen extends Notifier<bool> {
  @override
  bool build() => false;

  void toggle() => state = !state;
  void close() => state = false;
}

final chatPanelOpenProvider = NotifierProvider<ChatPanelOpen, bool>(ChatPanelOpen.new);

/// 会話の 1 項目。
sealed class ChatItem {
  const ChatItem();
}

class UserItem extends ChatItem {
  const UserItem(this.text);
  final String text;
}

class AssistantItem extends ChatItem {
  const AssistantItem(this.text, {this.streaming = false});
  final String text;
  final bool streaming;
}

enum CommandStatus { running, success, failure, stopped }

class CommandItem extends ChatItem {
  const CommandItem({required this.id, required this.command, this.status = CommandStatus.running, this.output = ''});
  final String id;
  final String command;
  final CommandStatus status;
  final String output;

  CommandItem finished(CommandStatus status, [String output = '']) =>
      CommandItem(id: id, command: command, status: status, output: output);
}

class NoticeItem extends ChatItem {
  const NoticeItem(this.text, {this.isError = false});
  final String text;
  final bool isError;
}

class ChatState {
  const ChatState({
    this.items = const [],
    this.busy = false,
    this.problem,
    this.status,
    this.busySince,
    this.thinking = '',
  });

  final List<ChatItem> items;

  /// 応答中。
  final bool busy;

  /// 続けられない理由（再試行を出す）。
  final ChatProblem? problem;

  /// 応答を待っている間の一言（API の再試行中など）。
  final String? status;

  /// 応答が始まった時刻。
  final DateTime? busySince;

  /// 今の応答で考えている中身（送られてこなければ空）。
  final String thinking;
}

/// 割り込みに返事が無いとき、プロセスを止めるまでの時間。
const interruptTimeout = Duration(seconds: 3);

class ChatController extends Notifier<ChatState> {
  ClaudeProcess? _process;
  String? _sessionId;

  /// プロセスを捨てるたびに増やす。古いプロセスの出来事を無視するため。
  int _generation = 0;

  /// まだ返事が終わっていない発言（再試行で送り直す）。
  String? _unsent;
  String _messageId = '';
  final _streamed = <String>{};
  bool _stopping = false;
  bool _errorShown = false;
  Timer? _stopTimer;
  int _interrupts = 0;

  /// 入力欄の書きかけ（パネルを閉じても残す）。
  String draft = '';

  @override
  ChatState build() {
    ref.onDispose(shutdown);
    return const ChatState();
  }

  void _set({
    List<ChatItem>? items,
    bool? busy,
    ChatProblem? problem,
    bool clearProblem = false,
    String? status,
    String? thinking,
  }) {
    final nowBusy = busy ?? state.busy;
    final started = nowBusy && !state.busy;
    state = ChatState(
      items: items ?? state.items,
      busy: nowBusy,
      busySince: !nowBusy
          ? null
          : started
          ? DateTime.now()
          : state.busySince,
      thinking: started ? '' : thinking ?? state.thinking,
      problem: clearProblem ? null : problem ?? state.problem,
      status: status,
    );
  }

  void _add(ChatItem item) => _set(items: [...state.items, item]);

  /// 起動できるかを先に確かめる（パネルを開いたとき）。
  Future<void> check() async {
    if (_process != null || state.busy) return;
    final generation = _generation;
    try {
      await ref.read(claudePrepareProvider)();
      if (generation == _generation) _set(clearProblem: true);
    } on ChatProblem catch (p) {
      if (generation == _generation) _set(problem: p);
    } catch (e) {
      if (generation == _generation) _set(problem: _startFailed(e));
    }
  }

  static ChatProblem _startFailed(Object e) =>
      ChatProblem(title: 'Claude Code を起動できません', detail: '$e', next: '内容を確かめて、再試行してください。');

  /// 発言を送る。送れなかった（空・応答中）なら `false`。
  bool send(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty || state.busy) return false;
    _unsent = trimmed;
    _set(items: [...state.items, UserItem(trimmed)], busy: true, clearProblem: true);
    unawaited(_dispatch(trimmed));
    return true;
  }

  /// ［再試行］。送れていない発言があれば送り直し、無ければ起動できるかを確かめ直す。
  Future<void> retry() async {
    final text = _unsent;
    if (state.busy) return;
    if (text == null) {
      _set(clearProblem: true);
      return check();
    }
    _set(busy: true, clearProblem: true);
    await _dispatch(text);
  }

  Future<void> _dispatch(String text) async {
    final generation = _generation;
    _errorShown = false;
    var process = _process;
    if (process == null) {
      try {
        final launch = await ref.read(claudePrepareProvider)(resume: _sessionId);
        if (generation != _generation) return;
        process = await ref.read(claudeLauncherProvider)(launch);
      } on ChatProblem catch (p) {
        if (generation == _generation) _set(busy: false, problem: p);
        return;
      } catch (e) {
        if (generation == _generation) _set(busy: false, problem: _startFailed(e));
        return;
      }
      if (generation != _generation) return process.kill();
      _attach(process, generation);
    }
    process.writeLine(userMessageLine(text));
  }

  void _attach(ClaudeProcess process, int generation) {
    _process = process;
    final done = Completer<void>();
    process.lines.listen(
      (line) {
        if (generation != _generation) return;
        for (final event in parseClaudeLine(line)) {
          _onEvent(event);
        }
      },
      onError: (_) {},
      onDone: done.complete,
    );
    unawaited(
      process.exitCode.then((code) async {
        // 最後の行を読み切ってから扱う
        await done.future.timeout(const Duration(seconds: 1), onTimeout: () {});
        if (generation == _generation) _onExit(process, code);
      }),
    );
  }

  void _onEvent(ClaudeEvent event) {
    switch (event) {
      case SessionStarted(:final sessionId):
        _sessionId = sessionId;
      case MessageStarted(:final messageId):
        _messageId = messageId;
      case TextStarted():
        _closeText();
      case ThinkingDelta(:final text):
        _set(thinking: state.thinking + text);
      case TextDelta(:final text):
        _streamed.add(_messageId);
        final last = state.items.lastOrNull;
        if (last is AssistantItem && last.streaming) {
          _set(items: [...state.items.take(state.items.length - 1), AssistantItem(last.text + text, streaming: true)]);
        } else {
          _add(AssistantItem(text, streaming: true));
        }
      case AssistantText(:final messageId, :final text, :final error):
        if (error == 'authentication_failed') {
          _errorShown = true;
          _set(
            problem: ChatProblem(
              title: 'Claude Code にログインしていません',
              detail: text,
              next: '端末で `claude` を起動して `/login` してから、再試行してください。',
            ),
          );
        } else if (error != null) {
          _errorShown = true;
          _add(NoticeItem(text, isError: true));
        } else if (!_streamed.contains(messageId) && text.trim().isNotEmpty) {
          _add(AssistantItem(text));
        }
      case CommandStarted(:final id, :final command):
        _closeText();
        _add(CommandItem(id: id, command: command));
      case CommandFinished(:final id, :final output, :final isError):
        final status = _stopping
            ? CommandStatus.stopped
            : isError
            ? CommandStatus.failure
            : CommandStatus.success;
        _set(
          items: [
            for (final item in state.items)
              if (item is CommandItem && item.id == id) item.finished(status, output) else item,
          ],
        );
      case ApiRetry(:final attempt, :final maxRetries):
        _set(status: 'API に再接続しています（$attempt / $maxRetries）');
      case TurnFinished():
        _onTurnFinished(event);
    }
  }

  void _closeText() {
    final last = state.items.lastOrNull;
    if (last is AssistantItem && last.streaming) {
      _set(items: [...state.items.take(state.items.length - 1), AssistantItem(last.text)]);
    }
  }

  /// 応答中のまま残った項目を閉じる。
  List<ChatItem> _settled(CommandStatus commandStatus) => [
    for (final item in state.items)
      switch (item) {
        AssistantItem(streaming: true, :final text) => AssistantItem(text),
        CommandItem(status: CommandStatus.running) => item.finished(commandStatus),
        _ => item,
      },
  ];

  void _onTurnFinished(TurnFinished turn) {
    _stopTimer?.cancel();
    final stopped = _stopping;
    _stopping = false;
    final items = _settled(stopped ? CommandStatus.stopped : CommandStatus.failure);
    if (stopped) {
      _unsent = null;
      items.add(const NoticeItem('止めました'));
    } else if (turn.errors.any((e) => e.contains('No conversation found'))) {
      _sessionId = null;
      items.add(const NoticeItem('前の会話を再開できませんでした。次の送信は新しい会話になります。', isError: true));
      _discardProcess();
    } else if (state.problem != null) {
      // ログインし直したあとは、新しいプロセスで送り直す
      _discardProcess();
    } else {
      _unsent = null;
      if (turn.isError && !_errorShown) {
        final reason = turn.text ?? turn.errors.join('\n');
        items.add(NoticeItem(reason.isEmpty ? '応答がエラーで終わりました' : reason, isError: true));
      }
    }
    _set(items: items, busy: false);
  }

  void _onExit(ClaudeProcess process, int code) {
    if (!identical(process, _process)) return;
    _process = null;
    _generation++;
    _stopTimer?.cancel();
    final stopped = _stopping;
    _stopping = false;
    if (stopped) {
      _unsent = null;
      _set(items: [..._settled(CommandStatus.stopped), const NoticeItem('止めました')], busy: false);
      return;
    }
    final tail = process.stderrTail;
    _set(
      items: _settled(CommandStatus.failure),
      busy: false,
      problem:
          state.problem ??
          ChatProblem(
            title: '`claude` が終了しました（終了コード $code）',
            detail: tail.isEmpty ? null : tail,
            next: _unsent == null ? '次の送信で、会話の続きから始めます。' : '再試行すると、会話の続きから送り直します。',
          ),
    );
  }

  /// ［止める］。割り込みを送り、返事が無ければプロセスを止める（次の送信は `--resume`）。
  void stop() {
    if (!state.busy || _stopping) return;
    final process = _process;
    if (process == null) {
      // 起動の準備中
      _generation++;
      _unsent = null;
      _set(items: [...state.items, const NoticeItem('止めました')], busy: false);
      return;
    }
    _stopping = true;
    process.writeLine(interruptLine('interrupt-${++_interrupts}'));
    _stopTimer = Timer(interruptTimeout, () {
      _discardProcess();
      _stopping = false;
      _unsent = null;
      _set(items: [..._settled(CommandStatus.stopped), const NoticeItem('止めました')], busy: false);
    });
  }

  /// ［新しい会話］。プロセスを作り直す。
  void newConversation() {
    shutdown();
    _sessionId = null;
    _unsent = null;
    _streamed.clear();
    state = const ChatState();
    unawaited(check());
  }

  void _discardProcess() {
    _generation++;
    _process?.kill();
    _process = null;
  }

  /// 子プロセスを終了させる（アプリの終了時）。
  void shutdown() {
    _stopTimer?.cancel();
    _stopping = false;
    _discardProcess();
  }
}

final chatControllerProvider = NotifierProvider<ChatController, ChatState>(ChatController.new);
