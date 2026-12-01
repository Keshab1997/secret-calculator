import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../widgets/chat_bubble.dart';
import '../widgets/emoji_keyboard.dart';
import '../widgets/messaging_style.dart';
import '../widgets/sticker_keyboard.dart';

/// The message input area: text field, hold-to-record voice mic, attach /
/// camera buttons, emoji + sticker keyboards, and the reply-to bar.
///
/// Stateless: all state is passed in and all actions are reported through
/// callbacks. The screen owns Firebase access and all mutable state.
class ChatComposer extends StatelessWidget {
  final TextEditingController messageController;
  final bool showEmojiPicker;
  final bool showStickerKeyboard;
  final bool isRecordingVoice;
  final int recordingSeconds;
  final bool micCancelArmed;
  final ChatThemePalette theme;
  final Color ink;
  final Color sub;
  final dynamic replyingTo; // ChatMessage? — typed as dynamic to avoid importing the model

  /// Fired whenever the text field content changes.
  final void Function(String) onInputChanged;

  /// Fired when the keyboard inserts content (e.g. sticker images).
  final void Function(KeyboardInsertedContent) onContentInserted;

  /// Fired on mic pointer down / move / up / cancel.
  final void Function(PointerDownEvent) onMicPointerDown;
  final void Function(PointerMoveEvent) onMicPointerMove;
  final void Function(PointerUpEvent) onMicPointerUp;
  final void Function(PointerCancelEvent) onMicPointerCancel;

  /// Fired when the user sends text (from send button or text submission).
  final void Function(String text) onSendText;

  /// Fired when the user taps the emoji icon button (toggles emoji picker).
  final VoidCallback onToggleEmoji;

  /// Fired when the user taps the "Emoji" chip (shows emoji picker).
  final VoidCallback onShowEmoji;

  /// Fired when the user taps the "Stickers" chip (shows sticker keyboard).
  final VoidCallback onShowStickers;

  /// Fired when the user closes the keyboard panels.
  final VoidCallback onCloseKeyboard;

  /// Fired when the user taps attach photo.
  final VoidCallback onAttachPhoto;

  /// Fired when the user taps camera.
  final VoidCallback onTakePhoto;

  /// Fired when the user selects a sticker emoji.
  final void Function(String emoji) onStickerSelected;

  /// Fired when the user cancels the current reply.
  final VoidCallback onCancelReply;

  /// Fired when the text field is tapped.
  final VoidCallback onTextFieldTap;

  const ChatComposer({
    super.key,
    required this.messageController,
    required this.showEmojiPicker,
    required this.showStickerKeyboard,
    required this.isRecordingVoice,
    required this.recordingSeconds,
    required this.micCancelArmed,
    required this.theme,
    required this.ink,
    required this.sub,
    this.replyingTo,
    required this.onInputChanged,
    required this.onContentInserted,
    required this.onMicPointerDown,
    required this.onMicPointerMove,
    required this.onMicPointerUp,
    required this.onMicPointerCancel,
    required this.onSendText,
    required this.onToggleEmoji,
    required this.onShowEmoji,
    required this.onShowStickers,
    required this.onCloseKeyboard,
    required this.onAttachPhoto,
    required this.onTakePhoto,
    required this.onStickerSelected,
    required this.onCancelReply,
    required this.onTextFieldTap,
  });

  @override
  Widget build(BuildContext context) {
    final hasTypedText = messageController.text.trim().isNotEmpty;

    return Column(
      children: [
        if (replyingTo != null) _buildReplyingToBar(context),
        // Keep the microphone mounted throughout hold-to-record gestures.
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
          child: SafeArea(
            top: false,
            bottom: !showEmojiPicker && !showStickerKeyboard,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: Container(
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(28),
                    ),
                    child: Row(
                      children: [
                        IconButton(
                          tooltip: 'Emoji keyboard',
                          icon: Icon(
                            showEmojiPicker
                                ? Icons.keyboard
                                : Icons.emoji_emotions_outlined,
                            color: Colors.blueGrey,
                          ),
                          onPressed: isRecordingVoice
                              ? null
                              : onToggleEmoji,
                        ),
                        Expanded(
                          child: isRecordingVoice
                              ? _buildRecordingIndicator()
                              : TextField(
                                  controller: messageController,
                                  contentInsertionConfiguration:
                                      ContentInsertionConfiguration(
                                        allowedMimeTypes: const [
                                          'image/png',
                                          'image/gif',
                                          'image/webp',
                                          'image/jpeg',
                                        ],
                                        onContentInserted: (content) {
                                          onContentInserted(content);
                                        },
                                      ),
                                  onChanged: onInputChanged,
                                  onTap: onTextFieldTap,
                                  minLines: 1,
                                  maxLines: 5,
                                  decoration: const InputDecoration(
                                    hintText: 'Message',
                                    border: InputBorder.none,
                                    contentPadding: EdgeInsets.symmetric(
                                      vertical: 12,
                                    ),
                                  ),
                                  style: TextStyle(
                                    color: ink,
                                    fontSize: 17,
                                  ),
                                  onSubmitted: onSendText,
                                ),
                        ),
                        IconButton(
                          tooltip: 'Attach photo',
                          icon: const Icon(
                            Icons.attach_file,
                            color: Colors.blueGrey,
                          ),
                          onPressed: isRecordingVoice
                              ? null
                              : onAttachPhoto,
                        ),
                        if (!hasTypedText && !isRecordingVoice)
                          IconButton(
                            tooltip: 'Camera',
                            icon: const Icon(
                              Icons.camera_alt_outlined,
                              color: Colors.blueGrey,
                            ),
                            onPressed: onTakePhoto,
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  decoration: BoxDecoration(
                    color: chatGreen,
                    shape: BoxShape.circle,
                  ),
                  // The Listener never unmounts across text/recording
                  // state changes, so a held pointer always gets its
                  // matching pointer-up or pointercancel event.
                  child: Listener(
                    behavior: HitTestBehavior.opaque,
                    onPointerDown: onMicPointerDown,
                    onPointerMove: onMicPointerMove,
                    onPointerUp: onMicPointerUp,
                    onPointerCancel: onMicPointerCancel,
                    child: IconButton(
                      // No tooltip while held: Tooltip triggers on
                      // long-press and would pop mid-recording.
                      tooltip: hasTypedText
                          ? 'Send Message'
                          : isRecordingVoice
                          ? null
                          : 'Hold to Record Voice Note',
                      icon: Icon(
                        hasTypedText
                            ? Icons.send_rounded
                            : micCancelArmed
                            ? Icons.delete_outline
                            : Icons.mic,
                        color: micCancelArmed && !hasTypedText
                            ? Colors.redAccent
                            : Colors.white,
                      ),
                      onPressed: hasTypedText
                          ? () {
                              HapticFeedback.selectionClick();
                              onSendText(messageController.text);
                            }
                          : () {},
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        // One animated container for the whole keyboard area, so the
        // panel slides open and shut instead of popping.
        AnimatedSize(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (showEmojiPicker || showStickerKeyboard)
                Container(
                  color: Colors.white,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Expanded(
                        child: TextButton.icon(
                          onPressed: onShowEmoji,
                          icon: const Icon(Icons.emoji_emotions_outlined),
                          label: const Text('Emoji'),
                        ),
                      ),
                      Expanded(
                        child: TextButton.icon(
                          onPressed: onShowStickers,
                          icon: const Icon(Icons.emoji_objects_outlined),
                          label: const Text('Stickers'),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Close keyboard',
                        onPressed: onCloseKeyboard,
                        icon: const Icon(Icons.keyboard_arrow_down),
                      ),
                    ],
                  ),
                ),
              if (showEmojiPicker)
                EmojiKeyboard(
                  controller: messageController,
                  onTextChanged: () => onInputChanged(messageController.text),
                  onEmojiSelected: (_) =>
                      onInputChanged(messageController.text),
                  backgroundColor: theme.appBarColor,
                ),
              if (showStickerKeyboard)
                StickerKeyboard(
                  onStickerSelected: onStickerSelected,
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildReplyingToBar(BuildContext context) {
    final isMe = replyingTo!.isMe;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: 14,
        vertical: 8,
      ),
      decoration: BoxDecoration(
        color: theme.appBarColor,
        border: Border(
          left: BorderSide(color: theme.accentColor, width: 4),
        ),
      ),
      child: Row(
        children: [
          Icon(Icons.reply, size: 18, color: theme.accentColor),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  isMe ? 'Replying to yourself' : 'Replying to Partner',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: theme.accentColor,
                  ),
                ),
                Text(
                  replyingTo!.text ?? '📷 Photo',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13, color: sub),
                ),
              ],
            ),
          ),
          IconButton(
            icon: const Icon(Icons.close, size: 18),
            onPressed: onCancelReply,
          ),
        ],
      ),
    );
  }

  Widget _buildRecordingIndicator() {
    return Container(
      alignment: Alignment.centerLeft,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: theme.backgroundColor,
        borderRadius: BorderRadius.circular(24),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.fiber_manual_record,
            color: Colors.redAccent,
            size: 16,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              micCancelArmed
                  ? 'Release to cancel'
                  : 'Recording ${recordingSeconds}s — release to send',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: ink, fontWeight: FontWeight.w500),
            ),
          ),
        ],
      ),
    );
  }
}
