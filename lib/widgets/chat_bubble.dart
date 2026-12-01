import 'dart:io';

import 'package:flutter/material.dart';

import '../services/media_cache_service.dart';
import '../widgets/messaging_style.dart';
import '../widgets/photo_upload_indicator.dart';
import '../widgets/sticker_art.dart';

/// A single incoming or outgoing message bubble: stateless, configured
/// entirely through params and callbacks. The screen owns all state and
/// Firebase access; this widget only renders and reports user gestures.
class ChatBubble extends StatelessWidget {
  final ChatMessage message;
  final ChatThemePalette theme;
  final Color ink;
  final Color sub;
  final String roomId;
  final bool isPlayingVoice;
  final double voiceProgress;
  final bool isArriving;
  final Animation<double>? arrivalAnimation;
  final String searchQuery;
  final VoidCallback onLongPress;
  final VoidCallback onReplySwipe;
  final VoidCallback onPlayVoice;
  final void Function(bool isVideo) onCall;
  final VoidCallback onViewImage;
  final VoidCallback onMessageActions;

  const ChatBubble({
    super.key,
    required this.message,
    required this.theme,
    required this.ink,
    required this.sub,
    required this.roomId,
    required this.isPlayingVoice,
    required this.voiceProgress,
    required this.isArriving,
    this.arrivalAnimation,
    required this.searchQuery,
    required this.onLongPress,
    required this.onReplySwipe,
    required this.onPlayVoice,
    required this.onCall,
    required this.onViewImage,
    required this.onMessageActions,
  });

  @override
  Widget build(BuildContext context) {
    final isSticker = message.text?.startsWith('sticker:v1:') ?? false;
    final uniqueReactions = message.reactions.values.toSet().toList();
    final isPlayingVoice = this.isPlayingVoice;
    final callText = message.callType == null
        ? null
        : callLogText(
            callType: message.callType,
            callSeconds: message.callSeconds,
            callOutcome: message.callOutcome,
            isMe: message.isMe,
          );

    final bubble = GestureDetector(
      onLongPress: onLongPress,
      onHorizontalDragEnd: (details) {
        if ((details.primaryVelocity ?? 0).abs() > 150) {
          onReplySwipe();
        }
      },
      child: Align(
        alignment: message.isMe ? Alignment.centerRight : Alignment.centerLeft,
        child: Column(
          crossAxisAlignment: message.isMe
              ? CrossAxisAlignment.end
              : CrossAxisAlignment.start,
          children: [
            Container(
              margin: const EdgeInsets.only(bottom: 4),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              constraints: BoxConstraints(
                maxWidth: MediaQuery.of(context).size.width * 0.76,
              ),
              decoration: BoxDecoration(
                gradient: message.isMe && !isSticker
                    ? LinearGradient(
                        colors: theme.myBubbleGradient,
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      )
                    : null,
                color: isSticker
                    ? Colors.transparent
                    : message.isMe
                    ? null
                    : theme.partnerBubbleColor,
                borderRadius: BorderRadius.only(
                  topLeft: Radius.circular(message.isMe ? 16 : 4),
                  topRight: Radius.circular(message.isMe ? 4 : 16),
                  bottomLeft: const Radius.circular(16),
                  bottomRight: const Radius.circular(16),
                ),
                boxShadow: isSticker
                    ? []
                    : [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.06),
                          blurRadius: 4,
                          offset: const Offset(0, 2),
                        ),
                      ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  if (message.replyToText != null)
                    Container(
                      margin: const EdgeInsets.only(bottom: 6),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.05),
                        borderRadius: BorderRadius.circular(8),
                        border: Border(
                          left: BorderSide(color: theme.accentColor, width: 3),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            message.replyToIsMe ? 'You' : 'Partner',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                              color: theme.accentColor,
                            ),
                          ),
                          Text(
                            message.replyToText!,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12,
                              color: Colors.black54,
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (message.callType != null)
                    InkWell(
                      onTap: () => onCall(message.callType == 'video'),
                      child: Padding(
                        padding: const EdgeInsets.all(8),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            CircleAvatar(
                              backgroundColor: Colors.black.withValues(
                                alpha: 0.04,
                              ),
                              child: Icon(
                                message.callType == 'video'
                                    ? Icons.videocam
                                    : Icons.call,
                                color: message.callSeconds == null
                                    ? Colors.red
                                    : chatGreen,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Flexible(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    callText?.title ?? '',
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w600,
                                      fontSize: 16,
                                    ),
                                  ),
                                  Text(
                                    callText?.detail ?? '',
                                    style: const TextStyle(
                                      color: Colors.black54,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    )
                  else if (message.imageUrl != null)
                    GestureDetector(
                      onTap: onViewImage,
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(12),
                          child: CachedChatImage(
                            imageUrl: message.imageUrl!,
                            roomId: roomId,
                            width: 220,
                            height: 220,
                          ),
                        ),
                      ),
                    ),
                  if (message.encryptedAudioData != null)
                    Container(
                      margin: const EdgeInsets.only(bottom: 6),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.22),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Semantics(
                            button: true,
                            label: isPlayingVoice
                                ? 'Pause voice note'
                                : 'Play voice note',
                            child: InkWell(
                              onTap: onPlayVoice,
                              child: CircleAvatar(
                                radius: 16,
                                backgroundColor: Colors.black12,
                                child: Icon(
                                  isPlayingVoice
                                      ? Icons.pause
                                      : Icons.play_arrow,
                                  color: ink,
                                  size: 20,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          ExcludeSemantics(
                            child: _VoiceWaveform(
                              seed: message.id,
                              progress: isPlayingVoice ? voiceProgress : 0,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Text(
                            isPlayingVoice
                                ? '${_voiceClock((voiceProgress * (message.audioDurationSeconds ?? 1)).round())} / ${_voiceClock(message.audioDurationSeconds ?? 1)}'
                                : _voiceClock(
                                    message.audioDurationSeconds ?? 1,
                                  ),
                            style: TextStyle(
                              color: ink,
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    )
                  else if (isSticker)
                    StickerArt(
                      emoji: message.text!.substring('sticker:v1:'.length),
                      size: 136,
                    )
                  else if (message.text != null && message.text!.isNotEmpty)
                    _messageText(
                      message,
                      TextStyle(color: ink, fontSize: 16, height: 1.3),
                      searchQuery,
                    ),
                  const SizedBox(height: 4),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (message.expiresAtMs != null) ...[
                        const Icon(
                          Icons.timer_outlined,
                          size: 11,
                          color: Colors.orangeAccent,
                        ),
                        const SizedBox(width: 3),
                      ],
                      Text(
                        '${message.timestamp.hour}:${message.timestamp.minute.toString().padLeft(2, '0')}',
                        style: TextStyle(color: sub, fontSize: 10),
                      ),
                      if (message.isMe) ...[
                        const SizedBox(width: 4),
                        Icon(
                          message.isSeen ? Icons.done_all : Icons.check,
                          size: 14,
                          color: message.isSeen ? Colors.lightBlue : sub,
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
            if (uniqueReactions.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 6, left: 6, right: 6),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: theme.appBarColor,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: theme.accentColor.withValues(alpha: 0.4),
                    ),
                  ),
                  child: Text(
                    '${uniqueReactions.join(' ')} ${message.reactions.length > 1 ? message.reactions.length : ''}'
                        .trim(),
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ),
          ],
        ),
      ),
    );

    if (!isArriving) return bubble;
    return SizeTransition(
      sizeFactor: CurvedAnimation(
        parent: arrivalAnimation!,
        curve: Curves.easeOutCubic,
      ),
      axis: Axis.vertical,
      child: FadeTransition(
        opacity: CurvedAnimation(
          parent: arrivalAnimation!,
          curve: Curves.easeOut,
        ),
        child: bubble,
      ),
    );
  }
}

/// The message body, with the active search query highlighted so matches
/// are visible in the list without reading them.
Widget _messageText(ChatMessage message, TextStyle style, String searchQuery) {
  final text = message.text!;
  final query = searchQuery.trim();
  if (query.isEmpty) return Text(text, style: style);
  final lower = text.toLowerCase();
  final q = query.toLowerCase();
  final spans = <TextSpan>[];
  var start = 0;
  while (start < text.length) {
    final index = lower.indexOf(q, start);
    if (index < 0) break;
    if (index > start) {
      spans.add(TextSpan(text: text.substring(start, index)));
    }
    spans.add(
      TextSpan(
        text: text.substring(index, index + q.length),
        style: TextStyle(
          background: Paint()..color = const Color(0xFFF5E28A),
          fontWeight: FontWeight.w600,
        ),
      ),
    );
    start = index + q.length;
  }
  if (start < text.length) {
    spans.add(TextSpan(text: text.substring(start)));
  }
  return Text.rich(TextSpan(style: style, children: spans));
}

/// m:ss
String _voiceClock(int seconds) =>
    '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';

/// One message still on its way out. Mutable on purpose: the same bubble is
/// updated with upload progress, then with the failure and its reason.
class PendingSend {
  PendingSend({
    required this.id,
    this.text,
    this.image,
    this.audioBase64,
    this.audioDurationSeconds,
    this.replyTarget,
  });

  final String id;
  final String? text;
  final File? image;
  final String? audioBase64;
  final int? audioDurationSeconds;
  final ChatMessage? replyTarget;

  /// Upload progress 0..1 while a photo is moving; null once it is queued.
  double? progress;

  /// Set when the send failed, with a reason worth reading.
  String? error;
}

/// The bubble for a message that is still on its way out: the photo (or the
/// text) is already in the conversation, with a progress ring while it
/// uploads and its own retry when it fails.
class ChatPendingBubble extends StatelessWidget {
  final PendingSend pending;
  final Color ink;
  final Color sub;
  final ChatThemePalette theme;
  final VoidCallback onRetry;
  final VoidCallback onRemove;

  const ChatPendingBubble({
    super.key,
    required this.pending,
    required this.ink,
    required this.sub,
    required this.theme,
    required this.onRetry,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    final failed = pending.error != null;
    final uploading = !failed && pending.progress != null;

    return Semantics(
      container: true,
      label: failed
          ? 'Message not sent. ${pending.error ?? 'It failed'}. Use the Retry button to try again.'
          : 'Sending message…',
      child: Align(
        alignment: Alignment.centerRight,
        child: Container(
          margin: const EdgeInsets.only(bottom: 4),
          constraints: BoxConstraints(
            maxWidth: MediaQuery.of(context).size.width * 0.75,
          ),
          decoration: BoxDecoration(
            color: failed
                ? const Color(0xFFFFE9E7)
                : theme.myBubbleGradient.first.withValues(alpha: 0.4),
            borderRadius: BorderRadius.circular(14),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.06),
                blurRadius: 4,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 10, 10, 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (pending.image != null)
                  PhotoUploadIndicator(
                    image: pending.image!,
                    progress: pending.progress,
                    failed: failed,
                  ),
                if (pending.image != null &&
                    pending.text != null &&
                    pending.text!.isNotEmpty)
                  const SizedBox(height: 6),
                if (pending.text != null && pending.text!.isNotEmpty)
                  Text(
                    pending.text!,
                    style: TextStyle(fontSize: 15, color: ink),
                  ),
                if (pending.audioBase64 != null)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.mic, size: 16, color: ink),
                      const SizedBox(width: 6),
                      Text('Voice message', style: TextStyle(fontSize: 15)),
                    ],
                  ),
                const SizedBox(height: 6),
                if (failed)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.error_outline,
                        size: 15,
                        color: Color(0xFFD64541),
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          pending.error!,
                          style: const TextStyle(
                            fontSize: 11.5,
                            color: Color(0xFFD64541),
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: onRetry,
                        style: TextButton.styleFrom(
                          minimumSize: const Size(0, 30),
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                        ),
                        child: const Text(
                          'Retry',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: chatGreen,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Discard',
                        visualDensity: VisualDensity.compact,
                        iconSize: 16,
                        icon: Icon(Icons.close, color: sub),
                        onPressed: onRemove,
                      ),
                    ],
                  )
                else if (pending.image != null)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.cloud_upload_outlined, size: 14, color: sub),
                      const SizedBox(width: 8),
                      Text(
                        uploading ? 'Uploading photo…' : 'Preparing photo…',
                        style: TextStyle(fontSize: 11.5, color: sub),
                      ),
                    ],
                  )
                else
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: ink.withValues(alpha: 0.55),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        'Sending…',
                        style: TextStyle(fontSize: 11.5, color: sub),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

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

/// Three dots that ripple in the header while the partner is typing — the
/// status line's version of the same activity the composer reports.
class TypingDots extends StatefulWidget {
  const TypingDots({super.key});

  @override
  State<TypingDots> createState() => _TypingDotsState();
}

class _TypingDotsState extends State<TypingDots>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 14,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) => Row(
          mainAxisSize: MainAxisSize.min,
          children: List.generate(3, (i) {
            final phase = (_controller.value + i / 3) % 1.0;
            final t = phase < 0.5 ? phase * 2 : (1 - phase) * 2;
            return Container(
              margin: EdgeInsets.only(right: i == 2 ? 0 : 3),
              width: 5,
              height: 5,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.amberAccent.withValues(alpha: 0.35 + 0.65 * t),
              ),
            );
          }),
        ),
      ),
    );
  }
}

/// Theme palette for a chat screen: colours for app bar, background, bubbles
/// and accents. Defined here so widget files can reference it without
/// importing the screen.
class ChatThemePalette {
  final String name;
  final Color appBarColor;
  final Color backgroundColor;
  final List<Color> myBubbleGradient;
  final Color partnerBubbleColor;
  final Color accentColor;

  const ChatThemePalette({
    required this.name,
    required this.appBarColor,
    required this.backgroundColor,
    required this.myBubbleGradient,
    required this.partnerBubbleColor,
    required this.accentColor,
  });

  /// The night palette, paired with the matching light preset below.
  static const ChatThemePalette dark = ChatThemePalette(
    name: 'Classic Green',
    appBarColor: Color(0xFF111B21),
    backgroundColor: Color(0xFF0B141A),
    myBubbleGradient: [Color(0xFF005C4B), Color(0xFF005C4B)],
    partnerBubbleColor: Color(0xFF202C33),
    accentColor: Color(0xFF25D366),
  );

  static const List<ChatThemePalette> presets = [
    ChatThemePalette(
      name: 'Classic Green',
      appBarColor: Colors.white,
      backgroundColor: Color(0xFFF5F1E8),
      myBubbleGradient: [Color(0xFFD9FDD3), Color(0xFFD9FDD3)],
      partnerBubbleColor: Colors.white,
      accentColor: Color(0xFF168B53),
    ),
    ChatThemePalette(
      name: 'Rose Garden',
      appBarColor: Color(0xFFFFF7F8),
      backgroundColor: Color(0xFFFFF0F3),
      myBubbleGradient: [Color(0xFFFFD5E2), Color(0xFFFFC7D8)],
      partnerBubbleColor: Color(0xFFFFFBFC),
      accentColor: Color(0xFFC04868),
    ),
    ChatThemePalette(
      name: 'Love Letter',
      appBarColor: Color(0xFFFFF8F4),
      backgroundColor: Color(0xFFFFF1E8),
      myBubbleGradient: [Color(0xFFFFE0CB), Color(0xFFFFD1B5)],
      partnerBubbleColor: Color(0xFFFFFCF8),
      accentColor: Color(0xFFBC684B),
    ),
    ChatThemePalette(
      name: 'Lavender Bloom',
      appBarColor: Color(0xFFFAF7FF),
      backgroundColor: Color(0xFFF2EEFF),
      myBubbleGradient: [Color(0xFFE7D9FF), Color(0xFFDCC9FF)],
      partnerBubbleColor: Color(0xFFFFFDFF),
      accentColor: Color(0xFF7554AA),
    ),
  ];

  static const List<ChatThemePalette> darkPresets = [
    dark,
    ChatThemePalette(
      name: 'Rose Garden',
      appBarColor: Color(0xFF2C1922),
      backgroundColor: Color(0xFF1A1117),
      myBubbleGradient: [Color(0xFF714354), Color(0xFF573143)],
      partnerBubbleColor: Color(0xFF2A2028),
      accentColor: Color(0xFFFF9EB8),
    ),
    ChatThemePalette(
      name: 'Love Letter',
      appBarColor: Color(0xFF2D211B),
      backgroundColor: Color(0xFF1A1411),
      myBubbleGradient: [Color(0xFF71503D), Color(0xFF5E402F)],
      partnerBubbleColor: Color(0xFF2B231F),
      accentColor: Color(0xFFFFC098),
    ),
    ChatThemePalette(
      name: 'Lavender Bloom',
      appBarColor: Color(0xFF241B32),
      backgroundColor: Color(0xFF15121D),
      myBubbleGradient: [Color(0xFF51406E), Color(0xFF403257)],
      partnerBubbleColor: Color(0xFF27222F),
      accentColor: Color(0xFFC6AAFF),
    ),
  ];
}

/// One chat message, with all its metadata.
class ChatMessage {
  final String id;
  final String? callType;
  final int? callSeconds;
  final String? callOutcome;
  final String? text;
  final String? imageUrl;
  final String? encryptedAudioData;
  final int? audioDurationSeconds;
  final bool isMe;
  final bool isSeen;
  final DateTime timestamp;
  final String? replyToText;
  final bool replyToIsMe;
  final Map<String, String> reactions;
  final int? expiresAtMs;

  ChatMessage({
    required this.id,
    this.callType,
    this.callSeconds,
    this.callOutcome,
    this.text,
    this.imageUrl,
    this.encryptedAudioData,
    this.audioDurationSeconds,
    required this.isMe,
    this.isSeen = false,
    required this.timestamp,
    this.replyToText,
    this.replyToIsMe = false,
    this.reactions = const <String, String>{},
    this.expiresAtMs,
  });
}
