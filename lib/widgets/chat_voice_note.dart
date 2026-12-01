import 'package:flutter/material.dart';

import 'messaging_style.dart';

/// Deterministic pseudo-waveform for a voice note: seeded from the message
/// id, so the same note always draws the same bars — stable across rebuilds
/// and app launches, with no audio decoding and no network.
List<double> voiceWaveformHeights(String seed, {int barCount = 24}) {
  var hash = 0x811c9dc5;
  for (final unit in seed.codeUnits) {
    hash = ((hash ^ unit) * 0x01000193) & 0xFFFFFFFF;
  }
  final heights = <double>[];
  for (var i = 0; i < barCount; i++) {
    hash = (hash + 0x9e3779b9) & 0xFFFFFFFF;
    final z = (hash ^ (hash >> 16)) & 0xFFFFFFFF;
    heights.add(0.25 + (z % 1000) / 1000 * 0.75);
  }
  return heights;
}

/// m:ss
String _voiceClock(int seconds) =>
    '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';

/// A voice note's presentation inside a chat bubble: play/pause affordance,
/// deterministic waveform and a clock.
///
/// Purely presentational — playback state and native calls stay with the
/// host (the screen owns them); this widget renders the given playback state
/// and reports taps through [onPlayPause].
class ChatVoiceNote extends StatelessWidget {
  const ChatVoiceNote({
    super.key,
    required this.messageId,
    required this.isPlaying,
    required this.progress,
    required this.durationSeconds,
    required this.ink,
    required this.onPlayPause,
  });

  /// Waveform seed; the same id always draws the same bars.
  final String messageId;
  final bool isPlaying;

  /// Played fraction of the note, 0..1. Ignored while idle (bars stay
  /// unfilled until playback starts).
  final double progress;
  final int durationSeconds;
  final Color ink;
  final VoidCallback onPlayPause;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.22),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            button: true,
            label: isPlaying ? 'Pause voice note' : 'Play voice note',
            child: InkWell(
              onTap: onPlayPause,
              child: CircleAvatar(
                radius: 16,
                backgroundColor: Colors.black12,
                child: Icon(
                  isPlaying ? Icons.pause : Icons.play_arrow,
                  color: ink,
                  size: 20,
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),
          ExcludeSemantics(
            child: _VoiceWaveform(
              seed: messageId,
              progress: isPlaying ? progress : 0,
            ),
          ),
          const SizedBox(width: 10),
          Text(
            isPlaying
                ? '${_voiceClock((progress * durationSeconds).round())} / ${_voiceClock(durationSeconds)}'
                : _voiceClock(durationSeconds),
            style: TextStyle(
              color: ink,
              fontSize: 12,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}

/// The note's bars: played portion in accent green, the rest soft white.
class _VoiceWaveform extends StatelessWidget {
  final String seed;
  final double progress;

  static const double _height = 28;

  const _VoiceWaveform({required this.seed, required this.progress});

  @override
  Widget build(BuildContext context) {
    final heights = voiceWaveformHeights(seed);
    return SizedBox(
      width: 120,
      height: _height,
      child: Row(
        children: [
          for (var i = 0; i < heights.length; i++) ...[
            if (i > 0) const SizedBox(width: 2),
            Expanded(
              child: Center(
                child: Container(
                  width: 3,
                  height: (_height * heights[i]).clamp(6.0, _height),
                  decoration: BoxDecoration(
                    color: progress > 0 && i / heights.length <= progress
                        ? chatGreen
                        : Colors.white.withValues(alpha: 0.5),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
