import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme.dart';
import '../../core/ipc/messages.dart';
import '../../data/audio_repository.dart';
import '../../data/daemon_connection.dart';
import '../home/connection_status.dart';

/// アプリ別音量。再生中のアプリごとに音量とミュートを変える（キーボードは無くても使える）。
class AudioPage extends ConsumerWidget {
  const AudioPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final conn = ref.watch(daemonConnectionProvider);
    final audio = ref.watch(audioProvider);
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;

    Widget message(Widget child) => SizedBox(height: 360, child: child);
    final retry = FilledButton.tonalIcon(
      onPressed: () => ref.read(audioProvider.notifier).refresh(),
      icon: const Icon(Icons.refresh_rounded),
      label: const Text('再試行'),
    );

    return ListView(
      padding: const EdgeInsets.fromLTRB(8, 0, 16, 16),
      children: [
        Row(
          children: [
            Expanded(child: Text('音量', style: text.headlineSmall)),
            IconButton.filledTonal(
              tooltip: '読み直す',
              onPressed: conn.phase == DaemonPhase.connected
                  ? () => ref.read(audioProvider.notifier).refresh()
                  : () => ref.read(daemonConnectionProvider.notifier).retry(),
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
        ),
        const SizedBox(height: 16),
        if (audio.writeError case final e?)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text('変更できませんでした: ${e.message}', style: TextStyle(color: scheme.error)),
          ),
        if (conn.phase != DaemonPhase.connected)
          message(const StatusMessage(icon: Icons.power_off_rounded, title: 'デーモンに繋がっていません'))
        else if (audio.loading)
          message(const StatusMessage(icon: Icons.volume_up_rounded, title: '再生中のアプリを調べています…', loading: true))
        else if (audio.error case final e?)
          message(
            StatusMessage(
              icon: Icons.volume_off_rounded,
              title: '音量を操作できません',
              message: e.code == IpcError.unknownMethod ? 'デーモンが古いため使えません。デーモンを更新してください' : e.message,
              action: retry,
            ),
          )
        else if (audio.apps.isEmpty)
          message(
            const StatusMessage(icon: Icons.music_off_rounded, title: '再生中のアプリはありません', message: 'アプリで音を再生すると、ここに出ます。'),
          )
        else
          for (final app in audio.apps) _AppTile(key: ValueKey(app.id), app: app, volume: audio.volumeOf(app)),
      ],
    );
  }
}

class _AppTile extends ConsumerWidget {
  const _AppTile({super.key, required this.app, required this.volume});

  final AudioApp app;

  /// 画面に出す音量（操作中は、つまみの値）。
  final int volume;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final notifier = ref.read(audioProvider.notifier);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          child: Row(
            children: [
              IconButton.filledTonal(
                tooltip: app.muted ? '${app.name} のミュートを解除' : '${app.name} をミュート',
                isSelected: app.muted,
                onPressed: () => notifier.setMute(app.id, !app.muted),
                style: app.muted
                    ? IconButton.styleFrom(
                        backgroundColor: scheme.errorContainer,
                        foregroundColor: scheme.onErrorContainer,
                      )
                    : null,
                icon: Icon(app.muted ? Icons.volume_off_rounded : Icons.volume_up_rounded),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(app.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.titleSmall),
                    Slider(
                      // 100% を超える値は右端に出す（操作しない限り下げない）
                      value: volume.clamp(0, 100).toDouble(),
                      max: 100,
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      semanticFormatterCallback: (v) => '${app.name} ${v.round()}%',
                      onChangeStart: (_) => notifier.beginDrag(app.id),
                      onChanged: (v) => notifier.setVolume(app.id, v.round()),
                      onChangeEnd: (_) => notifier.endDrag(app.id),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 16),
              Container(
                width: 64,
                padding: const EdgeInsets.symmetric(vertical: 4),
                alignment: Alignment.center,
                decoration: BoxDecoration(color: scheme.surfaceContainerHigh, borderRadius: AppShapes.medium),
                child: Text('$volume%', style: text.labelLarge),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
