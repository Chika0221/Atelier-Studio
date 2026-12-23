// stream-json の行の解析。行は Claude Code 2.1.355 の実際の出力を、ID などを置き換えて縮めたもの。
import 'package:atelier_studio/features/agent/chat/claude_events.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('init から会話の ID を取る', () {
    final e = parseClaudeLine(
      '{"type":"system","subtype":"init","cwd":"/x/agent","session_id":"s-1","tools":["Bash"]}',
    );
    expect((e.single as SessionStarted).sessionId, 's-1');
  });

  test('テキストの増分', () {
    expect(
      (parseClaudeLine(
                '{"type":"stream_event","event":{"type":"message_start","message":{"id":"msg_1","role":"assistant","content":[]}},"parent_tool_use_id":null}',
              ).single
              as MessageStarted)
          .messageId,
      'msg_1',
    );
    expect(
      parseClaudeLine(
        '{"type":"stream_event","event":{"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}}',
      ).single,
      isA<TextStarted>(),
    );
    final delta = parseClaudeLine(
      '{"type":"stream_event","event":{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"接続中"}}}',
    );
    expect((delta.single as TextDelta).text, '接続中');
    expect(
      parseClaudeLine(
        '{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":""}}}',
      ),
      isEmpty,
    );
  });

  test('コマンドの実行と結果', () {
    final started =
        parseClaudeLine(
              '{"type":"assistant","message":{"id":"msg_1","content":[{"type":"tool_use","id":"toolu_1","name":"Bash",'
              '"input":{"command":"atelier status","description":"状態を確認する"}}]},"parent_tool_use_id":null}',
            ).single
            as CommandStarted;
    expect((started.id, started.command), ('toolu_1', 'atelier status'));

    final ok =
        parseClaudeLine(
              '{"type":"user","message":{"role":"user","content":[{"tool_use_id":"toolu_1","type":"tool_result",'
              '"content":"キーボード: connected","is_error":false}]}}',
            ).single
            as CommandFinished;
    expect((ok.id, ok.output, ok.isError), ('toolu_1', 'キーボード: connected', false));

    final denied =
        parseClaudeLine(
              '{"type":"user","message":{"role":"user","content":[{"type":"tool_result",'
              '"content":[{"type":"text","text":"Permission to use Bash has been denied."}],"is_error":true,"tool_use_id":"toolu_2"}]}}',
            ).single
            as CommandFinished;
    expect((denied.output, denied.isError), ('Permission to use Bash has been denied.', true));
  });

  test('最終結果と割り込み', () {
    final ok =
        parseClaudeLine(
              '{"type":"result","subtype":"success","is_error":false,"result":"できました","terminal_reason":"completed"}',
            ).single
            as TurnFinished;
    expect((ok.isError, ok.text, ok.interrupted), (false, 'できました', false));
    final aborted =
        parseClaudeLine(
              '{"type":"result","subtype":"error_during_execution","is_error":true,"terminal_reason":"aborted_streaming",'
              '"errors":["[ede_diagnostic] result_type=user"]}',
            ).single
            as TurnFinished;
    expect((aborted.isError, aborted.interrupted, aborted.errors.length), (true, true, 1));
    // 割り込みの知らせと、その返事は出さない
    expect(
      parseClaudeLine(
        '{"type":"user","message":{"role":"user","content":[{"type":"text","text":"[Request interrupted by user]"}]}}',
      ),
      isEmpty,
    );
    expect(
      parseClaudeLine('{"type":"control_response","response":{"subtype":"success","request_id":"int-1"}}'),
      isEmpty,
    );
  });

  test('ログインしていないときのエラー', () {
    final e =
        parseClaudeLine(
              '{"type":"assistant","message":{"id":"m","model":"<synthetic>","content":[{"type":"text",'
              '"text":"Not logged in · Please run /login"}]},"parent_tool_use_id":null,"error":"authentication_failed"}',
            ).single
            as AssistantText;
    expect((e.error, e.text), ('authentication_failed', 'Not logged in · Please run /login'));
  });

  test('JSON でない行・使わない行は読み飛ばす', () {
    for (final line in [
      '',
      'warning: x',
      '[1]',
      '{"type":"rate_limit_event"}',
      '{"type":"system","subtype":"status"}',
    ]) {
      expect(parseClaudeLine(line), isEmpty, reason: line);
    }
  });
}
