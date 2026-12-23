// `claude -p --output-format stream-json` の 1 行を、チャットで使う出来事に変える純粋な関数。
// 形式は Claude Code 2.1.355 の実際の出力で確かめた。知らない行は読み飛ばす。
import 'dart:convert';

sealed class ClaudeEvent {
  const ClaudeEvent();
}

/// `system/init`。以後の `--resume` に使う会話の ID。
class SessionStarted extends ClaudeEvent {
  const SessionStarted(this.sessionId);
  final String sessionId;
}

/// 返事の 1 通が始まった（`message_start`）。
class MessageStarted extends ClaudeEvent {
  const MessageStarted(this.messageId);
  final String messageId;
}

/// 返事の中の文章の区切りが始まった。
class TextStarted extends ClaudeEvent {
  const TextStarted();
}

/// 返事の文章の増分（`--include-partial-messages`）。
class TextDelta extends ClaudeEvent {
  const TextDelta(this.text);
  final String text;
}

/// 考えている中身の増分。中身が送られてこない設定・モデルでは出ない。
class ThinkingDelta extends ClaudeEvent {
  const ThinkingDelta(this.text);
  final String text;
}

/// まとまった返事の文章。増分で受け取っていなければ、これを表示する。
class AssistantText extends ClaudeEvent {
  const AssistantText({required this.messageId, required this.text, this.error});
  final String messageId;
  final String text;

  /// API のエラーの種類（`authentication_failed`・`rate_limit` など）。
  final String? error;
}

/// コマンド（Bash）の実行を始めた。
class CommandStarted extends ClaudeEvent {
  const CommandStarted({required this.id, required this.command});
  final String id;
  final String command;
}

/// コマンドの結果。
class CommandFinished extends ClaudeEvent {
  const CommandFinished({required this.id, required this.output, required this.isError});
  final String id;
  final String output;
  final bool isError;
}

/// API の再試行中。
class ApiRetry extends ClaudeEvent {
  const ApiRetry(this.attempt, this.maxRetries);
  final int attempt;
  final int maxRetries;
}

/// 1 回の応答の終わり（`result`）。
class TurnFinished extends ClaudeEvent {
  const TurnFinished({required this.isError, this.text, this.errors = const [], this.interrupted = false});
  final bool isError;
  final String? text;
  final List<String> errors;

  /// 割り込みで止まった。
  final bool interrupted;
}

/// 1 行を出来事にする。JSON でない行・使わない行は空のリスト。
List<ClaudeEvent> parseClaudeLine(String line) {
  final Object? json;
  try {
    json = jsonDecode(line);
  } on FormatException {
    return const [];
  }
  if (json is! Map<String, Object?>) return const [];
  // サブエージェントの中の出来事は出さない
  if (json['parent_tool_use_id'] != null) return const [];
  switch (json['type']) {
    case 'system':
      switch (json['subtype']) {
        case 'init':
          if (json['session_id'] case final String id) return [SessionStarted(id)];
        case 'api_retry':
          return [ApiRetry(_int(json['attempt']), _int(json['max_retries']))];
      }
    case 'stream_event':
      final event = json['event'];
      if (event is! Map) return const [];
      switch (event['type']) {
        case 'message_start':
          if (event['message'] case {'id': final String id}) return [MessageStarted(id)];
        case 'content_block_start':
          if (event['content_block'] case {'type': 'text'}) return const [TextStarted()];
        case 'content_block_delta':
          if (event['delta'] case {'type': 'text_delta', 'text': final String text}) return [TextDelta(text)];
          if (event['delta'] case {'type': 'thinking_delta', 'thinking': final String text} when text.isNotEmpty) {
            return [ThinkingDelta(text)];
          }
      }
    case 'assistant':
      final message = json['message'];
      if (message is! Map) return const [];
      final id = message['id'] as String? ?? '';
      final error = json['error'] as String?;
      return [
        for (final block in _blocks(message['content']))
          if (block case {'type': 'text', 'text': final String text})
            AssistantText(messageId: id, text: text, error: error)
          else if (block case {
            'type': 'tool_use',
            'id': final String toolId,
            'input': final Map<Object?, Object?> input,
          })
            CommandStarted(id: toolId, command: input['command'] as String? ?? '${block['name']}'),
      ];
    case 'user':
      final message = json['message'];
      if (message is! Map) return const [];
      return [
        for (final block in _blocks(message['content']))
          if (block case {'type': 'tool_result', 'tool_use_id': final String id})
            CommandFinished(id: id, output: _resultText(block['content']), isError: block['is_error'] == true),
      ];
    case 'result':
      return [
        TurnFinished(
          isError: json['is_error'] == true,
          text: json['result'] as String?,
          errors: [for (final e in json['errors'] as List? ?? const []) '$e'],
          interrupted: '${json['terminal_reason']}'.startsWith('aborted'),
        ),
      ];
  }
  return const [];
}

int _int(Object? v) => v is num ? v.toInt() : 0;

Iterable<Map<Object?, Object?>> _blocks(Object? content) =>
    content is List ? content.whereType<Map<Object?, Object?>>() : const [];

String _resultText(Object? content) => switch (content) {
  final String s => s,
  final List<Object?> list => [
    for (final b in list)
      if (b case {'type': 'text', 'text': final String t}) t,
  ].join('\n'),
  _ => '',
};

/// 利用者の発言を `--input-format stream-json` の 1 行にする。
String userMessageLine(String text) => jsonEncode({
  'type': 'user',
  'message': {
    'role': 'user',
    'content': [
      {'type': 'text', 'text': text},
    ],
  },
});

/// 応答中の割り込み（`control_request`）の 1 行。
String interruptLine(String requestId) => jsonEncode({
  'type': 'control_request',
  'request_id': requestId,
  'request': {'subtype': 'interrupt'},
});
