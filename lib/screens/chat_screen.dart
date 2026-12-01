import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

import '../models/romantic_message_effect.dart';
import '../services/encryption_service.dart';
import '../services/firebase_service.dart';
import '../services/media_cache_service.dart';
import '../services/native_bridge_service.dart';
import '../services/notification_service.dart';
import '../widgets/app_toast.dart';
import '../widgets/chat_bubble.dart';
import '../widgets/chat_composer.dart';
import '../widgets/option_sheet.dart';
import '../widgets/romantic_effect_overlay.dart';
import '../widgets/messaging_style.dart';
import 'call_screen.dart';

export '../widgets/chat_bubble.dart'
    show ChatMessage, ChatThemePalette, PendingSend;

class ChatScreen extends StatefulWidget {
  @visibleForTesting
  final List<ChatMessage> initialMessages;
  final String contactName;
  final String? contactPhoto;
  const ChatScreen({
    super.key,
    this.initialMessages = const [],
    this.contactName = 'Paired contact',
    this.contactPhoto,
  });

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen>
    with WidgetsBindingObserver, TickerProviderStateMixin {
  final TextEditingController _messageController = TextEditingController();
  final TextEditingController _searchController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final List<ChatMessage> _messages = [];
  final Set<String> _seenMessageKeys = <String>{};
  final ImagePicker _picker = ImagePicker();
  final FirebaseService _firebase = FirebaseService();
  final EncryptionService _encryption = EncryptionService();
  final NotificationService _notifications = NotificationService();
  final NativeBridgeService _native = NativeBridgeService();

  // Animation controllers
  late AnimationController _messageAnimController;
  final Map<String, AnimationController> _emojiAnimControllers = {};

  StreamSubscription<DatabaseEvent>? _messagesSub;
  StreamSubscription<DatabaseEvent>? _statusSub;
  StreamSubscription<DatabaseEvent>? _callSub;
  Timer? _typingDebounce;
  Timer? _recordingTimer;

  bool _showEmojiPicker = false;
  bool _showStickerKeyboard = false;
  bool _isSearching = false;
  String _searchQuery = '';
  bool _isPartnerOnline = false;
  bool _isPartnerTyping = false;

  /// Id of the message that arrived most recently; only that bubble plays the
  /// entrance animation (see ChatBubble).
  String? _freshMessageId;
  RomanticMessageEffect? _activeRomanticEffect;
  int _romanticEffectSequence = 0;
  bool _myReportedTyping = false;
  String _partnerLastSeen = '';
  bool _messagesPrimed = false;
  AppLifecycleState _lifecycleState = AppLifecycleState.resumed;
  final Map<String, ({String cipher, String? plain})> _decryptCache = {};
  int _selectedThemeIndex = 0;
  int? _disappearingSeconds;
  ChatMessage? _replyingTo;

  /// Messages this phone is still sending, drawn at the end of the list until
  /// the room echoes them back.
  final List<PendingSend> _outgoing = [];

  bool _isRecordingVoice = false;
  int _recordingSeconds = 0;
  bool _micHeld = false;
  bool _micStarting = false;
  double? _micDownX;
  DateTime? _micDownAt;
  bool _micCancelArmed = false;
  String? _playingMessageId;

  /// Playback progress (0..1) of the note currently playing. The native side
  /// plays the decrypted audio, so the waveform is driven by a timer over the
  /// known duration rather than a decoder position.
  double _voiceProgress = 0;
  Timer? _voiceProgressTimer;
  Timer? _expiryDisplayTimer;
  bool _isShowingCall = false;
  bool _pickingExternalMedia = false;

  static const List<String> _reactionOptions = [
    '❤️',
    '😂',
    '😮',
    '😢',
    '🔥',
    '👍',
    '🎉',
    '🙏',
  ];

  ChatThemePalette get _theme => (MessagingPalette.isDark(context)
      ? ChatThemePalette.darkPresets
      : ChatThemePalette.presets)[_selectedThemeIndex];

  /// Text colours resolved against the active theme — dark mode flips these.
  Color get _ink => MessagingPalette.of(context).ink;
  Color get _sub => MessagingPalette.of(context).sub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _messages.addAll(widget.initialMessages);
    _disappearingSeconds = _firebase.disappearingSeconds;
    _firebase.updateOnlineStatus(true);

    // Animation controller for message entrance animations
    _messageAnimController = AnimationController(
      vsync: this,
      value: 1,
      duration: const Duration(milliseconds: 300),
    );

    _listenForMessages();
    _listenForPartnerStatus();
    _listenForIncomingCalls();
    // Local display only; authoritative message and image deletion is handled
    // by the scheduled server cleanup function.
    _expiryDisplayTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => _hideExpiredMessagesLocally(),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _typingDebounce?.cancel();
    _voiceProgressTimer?.cancel();
    _expiryDisplayTimer?.cancel();
    _recordingTimer?.cancel();
    _messagesSub?.cancel();
    _statusSub?.cancel();
    _callSub?.cancel();
    _native.stopRecording();
    _native.stopAudio();
    _messageController.dispose();
    _searchController.dispose();
    _scrollController.dispose();
    _messageAnimController.dispose();
    // Clean up emoji animation controllers
    for (final controller in _emojiAnimControllers.values) {
      controller.dispose();
    }
    _firebase.updateOnlineStatus(false, isTyping: false);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _lifecycleState = state;
    if (state == AppLifecycleState.resumed) {
      _firebase.updateOnlineStatus(true);
    } else {
      _myReportedTyping = false;
      _firebase.updateOnlineStatus(false, isTyping: false);
      if ((state == AppLifecycleState.paused ||
              state == AppLifecycleState.hidden) &&
          !_pickingExternalMedia &&
          !_micStarting &&
          !_isRecordingVoice &&
          !_isShowingCall) {
        _quickHide();
      }
    }
  }

  void _listenForIncomingCalls() {
    _callSub?.cancel();
    _callSub = _firebase.getCallStream().listen((event) {
      final raw = event.snapshot.value;
      if (raw == null || raw is! Map || !mounted) return;
      final callerId = raw['callerId']?.toString() ?? '';
      final status = raw['status']?.toString() ?? '';
      final isVideo = raw['type']?.toString() == 'video';

      if (status == 'ringing' &&
          callerId.isNotEmpty &&
          callerId != _firebase.myPeerId &&
          !_isShowingCall) {
        _isShowingCall = true;
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => CallScreen(
              isVideo: isVideo,
              isIncoming: true,
              contactName: widget.contactName,
            ),
          ),
        ).whenComplete(() {
          _isShowingCall = false;
        });
      }
    });
  }

  void _hideExpiredMessagesLocally() {
    if (!mounted || _messages.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final visible = _messages
        .where(
          (message) =>
              message.expiresAtMs == null || message.expiresAtMs! > now,
        )
        .toList();
    if (visible.length == _messages.length) return;
    setState(() {
      _messages
        ..clear()
        ..addAll(visible);
    });
  }

  String? _safeDecrypt(Object? rawValue, {String? cacheKey}) {
    if (rawValue is! String || rawValue.isEmpty) return null;
    if (cacheKey != null) {
      final cached = _decryptCache[cacheKey];
      if (cached != null && cached.cipher == rawValue) {
        return cached.plain;
      }
    }
    String? decoded;
    try {
      decoded = _encryption.decrypt(rawValue);
    } on FormatException {
      decoded = '[Unable to decrypt message]';
    }
    if (cacheKey != null) {
      _decryptCache[cacheKey] = (cipher: rawValue, plain: decoded);
    }
    return decoded;
  }

  void _listenForMessages() {
    _messagesSub?.cancel();
    _messagesSub = _firebase.getMessagesStream().listen((event) {
      final raw = event.snapshot.value;
      if (raw == null) {
        // A null initial snapshot represents an empty room, so the next
        // message is genuinely new rather than chat history to replay.
        _messagesPrimed = true;
        if (!mounted) return;
        setState(_messages.clear);
        return;
      }
      if (raw is! Map) {
        if (!mounted) return;
        setState(_messages.clear);
        return;
      }

      final entries = <MapEntry<String, Map<dynamic, dynamic>>>[];
      raw.forEach((key, value) {
        if (value is Map) {
          entries.add(MapEntry(key.toString(), value));
        }
      });

      entries.sort((a, b) {
        final tsA = (a.value['timestamp'] as int?) ?? 0;
        final tsB = (b.value['timestamp'] as int?) ?? 0;
        return tsA.compareTo(tsB);
      });

      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final rebuilt = <ChatMessage>[];
      final unseenPartnerKeys = <String>[];
      String? newPartnerMessageId;
      RomanticMessageEffect? newRomanticEffect;

      for (final entry in entries) {
        final message = entry.value;
        final messageTimestamp = message['timestamp'] as int?;
        final expiresInSeconds = message['expiresInSeconds'] as int?;
        final expiresAt =
            message['expiresAt'] as int? ??
            (messageTimestamp != null && expiresInSeconds != null
                ? messageTimestamp + expiresInSeconds * 1000
                : null);
        if (expiresAt != null && expiresAt <= nowMs) continue;

        final senderId = message['senderId']?.toString() ?? '';
        final isMe = senderId == _firebase.myPeerId;
        final isSeen = (message['seen'] as bool?) ?? false;

        if (!isMe && !isSeen) {
          unseenPartnerKeys.add(entry.key);
        }

        final reactions = <String, String>{};
        final rawReactions = message['reactions'];
        if (rawReactions is Map) {
          rawReactions.forEach((peer, emoji) {
            if (emoji is String && emoji.isNotEmpty) {
              reactions[peer.toString()] = emoji;
            }
          });
        }

        final replySender = message['replyToSenderId']?.toString();

        rebuilt.add(
          ChatMessage(
            id: entry.key,
            callType: message['callType'] as String?,
            callSeconds: message['callSeconds'] as int?,
            callOutcome: message['callOutcome'] as String?,
            text: _safeDecrypt(message['text'], cacheKey: '${entry.key}:t'),
            imageUrl: message['imageUrl'] as String?,
            encryptedAudioData: message['audioData'] as String?,
            audioDurationSeconds: message['audioDuration'] as int?,
            isMe: isMe,
            isSeen: isSeen,
            timestamp: DateTime.fromMillisecondsSinceEpoch(
              (message['timestamp'] as int?) ?? 0,
            ),
            replyToText: _safeDecrypt(
              message['replyToText'],
              cacheKey: '${entry.key}:r',
            ),
            replyToIsMe:
                replySender != null && replySender == _firebase.myPeerId,
            reactions: reactions,
            expiresAtMs: expiresAt,
          ),
        );

        final isNewKey = _seenMessageKeys.add(entry.key);
        final hasSmsContent =
            message['text'] != null ||
            message['imageUrl'] != null ||
            message['audioData'] != null;
        if (_messagesPrimed && isNewKey && hasSmsContent) {
          final effect = romanticEffectForMessage(rebuilt.last.text);
          if (effect != null) newRomanticEffect = effect;
          if (!isMe) newPartnerMessageId = entry.key;
        }
      }
      _messagesPrimed = true;

      if (unseenPartnerKeys.isNotEmpty &&
          _lifecycleState == AppLifecycleState.resumed) {
        _firebase.markMessagesSeen(unseenPartnerKeys);
      }

      if (!mounted) return;
      final previousCount = _messages.length;
      final previousNewestId = _messages.isEmpty ? null : _messages.last.id;
      setState(() {
        _messages
          ..clear()
          ..addAll(rebuilt);
        if (_lifecycleState == AppLifecycleState.resumed &&
            newRomanticEffect != null) {
          _activeRomanticEffect = newRomanticEffect;
          _romanticEffectSequence++;
        }
      });

      if (rebuilt.length > previousCount) {
        final newestId = rebuilt.isEmpty ? null : rebuilt.last.id;
        if (newestId != null && newestId != previousNewestId) {
          _freshMessageId = newestId;
          _messageAnimController.forward(from: 0);
        }
        _scrollToBottom();
      }

      // Only notify if the app is backgrounded while this chat stays mounted;
      // when the user is actively reading this chat, notifications are noisy.
      if (newPartnerMessageId != null &&
          _lifecycleState != AppLifecycleState.resumed) {
        _notifications.showFakeNotification(messageId: newPartnerMessageId);
      }
    });
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
        );
      }
    });
  }

  void _listenForPartnerStatus() {
    _statusSub?.cancel();
    _statusSub = _firebase.getPartnerStatusStream().listen((event) {
      final raw = event.snapshot.value;
      if (raw == null || raw is! Map) return;

      Map<dynamic, dynamic>? partnerData;
      if (raw.containsKey('isOnline') || raw.containsKey('lastSeen')) {
        partnerData = raw;
      } else {
        for (final entry in raw.entries) {
          if (entry.key.toString() != _firebase.myPeerId &&
              entry.value is Map) {
            partnerData = entry.value as Map<dynamic, dynamic>;
            break;
          }
        }
      }

      if (partnerData == null || !mounted) return;

      setState(() {
        _isPartnerOnline = (partnerData!['isOnline'] as bool?) ?? false;
        _isPartnerTyping =
            _isPartnerOnline && ((partnerData['isTyping'] as bool?) ?? false);
        final rawLastSeen = partnerData['lastSeen'];
        if (rawLastSeen is int) {
          final lastSeen = DateTime.fromMillisecondsSinceEpoch(rawLastSeen);
          _partnerLastSeen =
              '${lastSeen.hour}:${lastSeen.minute.toString().padLeft(2, '0')}';
        }
      });
    });
  }

  void _quickHide() {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _showEmojiPicker = false;
      _showStickerKeyboard = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.of(context).popUntil((route) => route.isFirst);
    });
  }

  void _onInputChanged(String value) {
    setState(() {});
    final isTyping = value.trim().isNotEmpty;
    if (isTyping != _myReportedTyping) {
      _myReportedTyping = isTyping;
      _firebase.updateTypingStatus(isTyping);
    }
    _typingDebounce?.cancel();
    if (isTyping) {
      _typingDebounce = Timer(const Duration(seconds: 2), () {
        if (_myReportedTyping) {
          _myReportedTyping = false;
          _firebase.updateTypingStatus(false);
        }
      });
    }
  }

  Future<void> _startVoiceRecording() async {
    try {
      await _startVoiceRecordingInner();
    } finally {
      _micStarting = false;
    }
  }

  Future<void> _startVoiceRecordingInner() async {
    final granted = await _native.ensureMicPermission();
    if (!granted) {
      if (!mounted) return;
      AppToast.show(
        context,
        'Microphone permission is required',
        kind: AppToastKind.warning,
      );
      return;
    }
    final path = await _native.startRecording();
    if (path == null) {
      if (mounted) {
        AppToast.show(
          context,
          'Could not start voice recording',
          kind: AppToastKind.error,
        );
      }
      return;
    }
    // The finger lifted (or the screen was disposed) while permission/start
    // was still resolving — e.g. the first-run permission dialog. Discard
    // instead of entering a stuck recording state with no pointer to release.
    if (!_micHeld || !mounted) {
      final stale = await _native.stopRecording();
      if (mounted) {
        AppToast.show(context, 'Hold to record a voice note');
      }
      if (stale != null) {
        try {
          await File(stale).delete();
        } catch (_) {}
      }
      return;
    }
    setState(() {
      _isRecordingVoice = true;
      _recordingSeconds = 0;
      // Close the emoji panel so a second finger can't insert text mid-hold
      // and flip the mic slot's icon branch while the gesture is live.
      _showEmojiPicker = false;
      _showStickerKeyboard = false;
    });
    _recordingTimer?.cancel();
    _recordingTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() => _recordingSeconds++);
    });
  }

  void _onMicPointerDown(PointerDownEvent event) {
    if (_micHeld || _micStarting || _isRecordingVoice) return;
    // The Listener also wraps the send button; a pointer down while text is
    // typed belongs to the send tap, not to voice recording.
    if (_messageController.text.trim().isNotEmpty) return;
    _micHeld = true;
    _micDownX = event.localPosition.dx;
    _micDownAt = DateTime.now();
    _micCancelArmed = false;
    _micStarting = true;
    _startVoiceRecording();
  }

  void _onMicPointerMove(PointerMoveEvent event) {
    if (!_micHeld || _micDownX == null) return;
    final armed = event.localPosition.dx < _micDownX! - 80;
    if (armed != _micCancelArmed) {
      setState(() => _micCancelArmed = armed);
    }
  }

  void _onMicPointerUp(PointerUpEvent event) {
    if (!_micHeld) return;
    _micHeld = false;
    final heldFor = DateTime.now().difference(_micDownAt ?? DateTime.now());
    _micDownX = null;
    _micDownAt = null;
    if (!_isRecordingVoice) {
      // Start still in flight; _startVoiceRecording will discard the file
      // and show the hold hint once it resolves.
      return;
    }
    // Recording active: the mic slot can't have flipped to the send icon
    // mid-hold (_isRecordingVoice keeps hasTypedText out of the icon branch),
    // so unconditionally resolve the gesture here.
    if (_micCancelArmed) {
      _micCancelArmed = false;
      _cancelVoiceRecording();
    } else if (heldFor.inMilliseconds >= 600 || _recordingSeconds >= 1) {
      _finishAndSendVoiceRecording();
    } else {
      _cancelVoiceRecording();
      if (mounted) {
        AppToast.show(context, 'Hold to record a voice note');
      }
    }
  }

  void _onMicPointerCancel(PointerCancelEvent event) {
    if (!_micHeld) return;
    _micHeld = false;
    _micDownX = null;
    _micDownAt = null;
    _micCancelArmed = false;
    if (!_isRecordingVoice) {
      return; // _startVoiceRecording will discard the stale start.
    }
    _cancelVoiceRecording();
  }

  Future<void> _cancelVoiceRecording() async {
    _recordingTimer?.cancel();
    // Reset the UI before the async native/file cleanup: dart:io futures
    // don't resolve under the test's fake-async zone, and the bar should
    // snap back instantly on cancel anyway.
    if (mounted) {
      setState(() {
        _isRecordingVoice = false;
        _recordingSeconds = 0;
        _micCancelArmed = false;
      });
    }
    final path = await _native.stopRecording();
    if (path != null) {
      try {
        await File(path).delete();
      } catch (_) {}
    }
  }

  Future<void> _finishAndSendVoiceRecording() async {
    _recordingTimer?.cancel();
    final duration = _recordingSeconds < 1 ? 1 : _recordingSeconds;
    final path = await _native.stopRecording();
    if (mounted) {
      setState(() {
        _isRecordingVoice = false;
        _recordingSeconds = 0;
      });
    }
    if (path == null) return;
    try {
      final file = File(path);
      if (!file.existsSync()) return;
      final bytes = await file.readAsBytes();
      await file.delete();
      if (bytes.isEmpty) return;
      await _sendMessage(
        text: '🎤 Voice note (${duration}s)',
        audioBase64: base64Encode(bytes),
        audioDurationSeconds: duration,
      );
    } catch (_) {}
  }

  Future<void> _togglePlayVoiceNote(ChatMessage message) async {
    if (message.encryptedAudioData == null) return;
    if (_playingMessageId == message.id) {
      _stopVoiceProgress();
      await _native.stopAudio();
      if (!mounted) return;
      setState(() => _playingMessageId = null);
      return;
    }
    setState(() {
      _playingMessageId = message.id;
      _voiceProgress = 0;
    });
    final ok = await _native.playEncryptedAudio(
      message.encryptedAudioData!,
      _encryption,
      durationSeconds: message.audioDurationSeconds,
    );
    if (!ok) {
      _stopVoiceProgress();
      if (mounted) setState(() => _playingMessageId = null);
      return;
    }
    _startVoiceProgress(message.audioDurationSeconds ?? 1);
  }

  void _startVoiceProgress(int durationSeconds) {
    _stopVoiceProgress();
    final total = durationSeconds < 1 ? 1 : durationSeconds;
    _voiceProgressTimer = Timer.periodic(const Duration(milliseconds: 200), (
      timer,
    ) {
      if (!mounted) return;
      setState(() {
        _voiceProgress = (_voiceProgress + 0.2 / total).clamp(0.0, 1.0);
      });
      if (_voiceProgress >= 1.0) timer.cancel();
    });
  }

  void _stopVoiceProgress() {
    _voiceProgressTimer?.cancel();
    _voiceProgressTimer = null;
    _voiceProgress = 0;
  }

  Future<void> _sendMessage({
    String? text,
    File? image,
    String? audioBase64,
    int? audioDurationSeconds,
  }) async {
    if (!mounted) return;
    if (text == null && image == null && audioBase64 == null) return;
    if (text != null &&
        text.trim().isEmpty &&
        image == null &&
        audioBase64 == null) {
      return;
    }

    // The bubble appears before the network is touched: the photo shows up in
    // the conversation while it uploads, carries its own progress, and its own
    // failure with a retry. A send never vanishes into a snackbar.
    final pending = PendingSend(
      id: 'local-${DateTime.now().microsecondsSinceEpoch}',
      text: text?.trim(),
      image: image,
      audioBase64: audioBase64,
      audioDurationSeconds: audioDurationSeconds,
      replyTarget: _replyingTo,
    );
    setState(() {
      _replyingTo = null;
      _outgoing.add(pending);
    });
    _messageController.clear();
    _typingDebounce?.cancel();
    _firebase.updateTypingStatus(false);
    _scrollToBottom();
    await _flushPending(pending);
  }

  Future<void> _flushPending(PendingSend pending) async {
    final sendingRoom = _firebase.getShortCode();
    try {
      ({String url, String path})? uploadedImage;
      if (pending.image != null) {
        if (mounted) setState(() => pending.progress = 0);
        uploadedImage = await _firebase.uploadImage(
          pending.image!,
          onProgress: (value) {
            if (!mounted) return;
            setState(() => pending.progress = value);
          },
        );
      }
      if (!mounted) return;
      if (sendingRoom != _firebase.getShortCode()) {
        // The user moved to another room mid-send; drop it quietly rather
        // than posting it into the wrong conversation.
        _removePending(pending);
        return;
      }
      final reply = pending.replyTarget;
      await _firebase.sendMessage(
        pending.text ?? '',
        imageUrl: uploadedImage?.url,
        imagePath: uploadedImage?.path,
        audioBase64: pending.audioBase64,
        audioDurationSeconds: pending.audioDurationSeconds,
        replyToText:
            reply?.text ?? (reply?.imageUrl != null ? '📷 Photo' : null),
        replyToSenderId: reply == null
            ? null
            : (reply.isMe ? _firebase.myPeerId : 'partner'),
        expiresInSeconds: _disappearingSeconds,
      );
      if (!mounted) return;
      _removePending(pending);
    } catch (e) {
      // The console line is for `flutter run`; the bubble is for the phone.
      debugPrint('send failed: $e');
      if (!mounted) return;
      setState(() {
        pending.progress = null;
        pending.error = _sendFailureReason(e);
      });
      HapticFeedback.mediumImpact();
    }
  }

  Future<void> _retryPending(PendingSend pending) async {
    HapticFeedback.selectionClick();
    setState(() {
      pending.error = null;
      pending.progress = 0;
    });
    await _flushPending(pending);
  }

  void _removePending(PendingSend pending) {
    if (!mounted) return;
    setState(() => _outgoing.removeWhere((p) => p.id == pending.id));
  }

  /// Names the step that actually failed. "Could not be sent" is true and
  /// useless: an upload that Storage refused and a message the room's rules
  /// rejected need different fixes.
  String _sendFailureReason(Object error) {
    if (error is MediaUploadException) return error.message;
    if (error is FirebaseException) {
      switch (error.code) {
        case 'permission-denied':
          return 'The room refused this message (permission denied).';
        case 'network-request-failed':
          return 'No connection — tap to retry.';
        case 'unavailable':
          return 'The database is unreachable right now.';
        default:
          return 'Send failed (${error.code}).';
      }
    }
    return 'Message could not be sent. Please try again.';
  }

  void _showErrorToast(String message) {
    if (!mounted) return;
    AppToast.show(context, message, kind: AppToastKind.error);
  }

  Future<void> _handleKeyboardContent(KeyboardInsertedContent content) async {
    final data = content.data;
    if (data == null || data.isEmpty) return;
    try {
      final tempFile = File(
        '${Directory.systemTemp.path}/kb_sticker_${DateTime.now().millisecondsSinceEpoch}.jpg',
      );
      await tempFile.writeAsBytes(data, flush: true);
      await _sendMessage(image: tempFile);
    } catch (_) {
      _showErrorToast('Could not send keyboard sticker');
    }
  }

  Future<void> _pickImage() async {
    _pickingExternalMedia = true;
    try {
      // Downscale before upload: keeps files under the 5 MB Storage rule
      // and makes uploads fast on mobile data.
      final XFile? image = await _picker.pickImage(
        source: ImageSource.gallery,
        maxWidth: 1280,
        maxHeight: 1280,
        imageQuality: 75,
      );
      if (image != null) {
        await _sendMessage(image: File(image.path));
      }
    } catch (_) {
      _showErrorToast('Could not open the gallery');
    } finally {
      _pickingExternalMedia = false;
    }
  }

  Future<void> _takePhoto() async {
    _pickingExternalMedia = true;
    try {
      final XFile? image = await _picker.pickImage(
        source: ImageSource.camera,
        maxWidth: 1280,
        maxHeight: 1280,
        imageQuality: 75,
      );
      if (image != null) {
        await _sendMessage(image: File(image.path));
      }
    } catch (_) {
      _showErrorToast('Could not open the camera');
    } finally {
      _pickingExternalMedia = false;
    }
  }

  Future<void> _showImageOptions() async {
    final choice = await showOptionSheet(
      context,
      title: 'Send a photo',
      subtitle: 'Photos are encrypted before they leave this phone',
      items: const [
        OptionSheetItem(
          value: 'gallery',
          icon: Icons.photo_library_outlined,
          label: 'Gallery',
        ),
        OptionSheetItem(
          value: 'camera',
          icon: Icons.camera_alt_outlined,
          label: 'Camera',
        ),
      ],
    );
    if (choice == 'gallery') {
      await _pickImage();
    } else if (choice == 'camera') {
      await _takePhoto();
    }
  }

  void _showCallOptions({bool isVideo = false}) {
    // Outgoing calls share the incoming-call exemption: an active call must
    // survive backgrounding (auto-lock) without being popped mid-call.
    _isShowingCall = true;
    Navigator.push(
      context,
      messagingRoute(
        CallScreen(isVideo: isVideo, contactName: widget.contactName),
      ),
    ).whenComplete(() {
      _isShowingCall = false;
    });
  }

  /// The chat's overflow menu: everything that acts on *this* conversation,
  /// and nothing that is really a device setting — those live on the profile
  /// (see `showSecuritySettingsSheet`).
  Future<void> _showChatOptions() async {
    final value = await showOptionSheet(
      context,
      title: widget.contactName,
      subtitle: 'Options for this secret conversation',
      items: [
        const OptionSheetItem(
          value: 'hide',
          icon: Icons.calculate_outlined,
          label: 'Quick Hide to Calculator',
        ),
        const OptionSheetItem(
          value: 'search',
          icon: Icons.search,
          label: 'Search Messages',
        ),
        OptionSheetItem(
          value: 'room_info',
          icon: Icons.verified_user_outlined,
          label: 'Room: ${_firebase.getShortCode()}',
          subtitle: 'Internal room ID; not enough to join',
        ),
        const OptionSheetItem(
          value: 'theme',
          icon: Icons.palette_outlined,
          label: 'Chat Theme',
          subtitle: 'Wallpaper and bubble colours',
        ),
        OptionSheetItem(
          value: 'disappearing',
          icon: Icons.timer_outlined,
          label: 'Disappearing messages',
          subtitle: _disappearingSeconds == null
              ? 'Off'
              : 'Clears after ${_formatDisappearing(_disappearingSeconds!)}',
        ),
        const OptionSheetItem(
          value: 'clear',
          icon: Icons.cleaning_services_outlined,
          label: 'Clear chat history',
          destructive: true,
        ),
        const OptionSheetItem(
          value: 're_pair',
          icon: Icons.link_off,
          label: 'Unpair this contact',
          destructive: true,
        ),
      ],
    );
    if (value == null || !mounted) return;
    switch (value) {
      case 'hide':
        _quickHide();
        break;
      case 'search':
        setState(() {
          _isSearching = !_isSearching;
          _searchQuery = '';
          _searchController.clear();
        });
        break;
      case 'room_info':
        _showRoomInfoDialog();
        break;
      case 'theme':
        _showThemePicker();
        break;
      case 'disappearing':
        _showDisappearingOptions();
        break;
      case 'clear':
        await _confirmClearChat();
        break;
      case 're_pair':
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Unpair this contact?'),
            content: const Text(
              'This removes the contact from this device. Shared message history is not deleted.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Unpair'),
              ),
            ],
          ),
        );
        if (confirmed != true) return;
        final leavingRoom = _firebase.getShortCode();
        try {
          await _firebase.leaveRoom();
        } catch (_) {
          if (mounted) {
            AppToast.show(
              context,
              'Could not unlink this contact. Check your connection and retry.',
              kind: AppToastKind.error,
            );
          }
          return;
        }
        MediaCacheService().clearRoomImages(leavingRoom);
        if (!mounted) return;
        Navigator.pop(context);
        break;
    }
  }

  /// The reaction row that heads the message sheet: one tap reacts and
  /// closes, and the current reaction wears a ring instead of a plain tint.
  Widget _buildReactionBar(ChatMessage message) {
    final myCurrentReaction = message.reactions[_firebase.myPeerId];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceAround,
        children: _reactionOptions.map((emoji) {
          final isSelected = myCurrentReaction == emoji;
          return InkWell(
            onTap: () {
              HapticFeedback.selectionClick();
              Navigator.pop(context);
              _firebase.toggleReaction(
                message.id,
                emoji,
                currentReaction: myCurrentReaction,
              );
            },
            customBorder: const CircleBorder(),
            child: Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: isSelected ? chatGreen.withValues(alpha: 0.12) : null,
                border: isSelected
                    ? Border.all(color: chatGreen, width: 1.6)
                    : null,
              ),
              child: Text(emoji, style: const TextStyle(fontSize: 26)),
            ),
          );
        }).toList(),
      ),
    );
  }

  Future<void> _showMessageActions(ChatMessage message) async {
    final canCopy = message.text != null && message.text!.isNotEmpty;
    final value = await showOptionSheet(
      context,
      title: 'Message',
      subtitle:
          'Sent ${message.timestamp.hour}:${message.timestamp.minute.toString().padLeft(2, '0')}',
      header: _buildReactionBar(message),
      items: [
        const OptionSheetItem(
          value: 'reply',
          icon: Icons.reply,
          label: 'Reply',
        ),
        if (canCopy)
          const OptionSheetItem(
            value: 'copy',
            icon: Icons.copy,
            label: 'Copy Text',
          ),
        const OptionSheetItem(
          value: 'delete',
          icon: Icons.delete_outline,
          label: 'Delete for Everyone',
          destructive: true,
        ),
      ],
    );
    if (value == null || !mounted) return;
    switch (value) {
      case 'reply':
        setState(() => _replyingTo = message);
        break;
      case 'copy':
        await Clipboard.setData(ClipboardData(text: message.text!));
        if (!mounted) return;
        AppToast.show(
          context,
          'Message copied to clipboard',
          kind: AppToastKind.success,
          duration: const Duration(seconds: 1),
        );
        break;
      case 'delete':
        _firebase.deleteMessage(message.id, imageUrl: message.imageUrl);
        break;
    }
  }

  void _showThemePicker() {
    final darkMode = MessagingPalette.isDark(context);
    final themes = darkMode
        ? ChatThemePalette.darkPresets
        : ChatThemePalette.presets;
    showModalBottomSheet(
      context: context,
      backgroundColor: darkMode ? const Color(0xFF1F2C33) : Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetContext) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(0, 10, 0, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _sheetHandle(),
              Padding(
                padding: const EdgeInsets.fromLTRB(22, 16, 22, 10),
                child: Text(
                  'Choose Chat Theme',
                  style: Theme.of(sheetContext).textTheme.titleLarge,
                ),
              ),
              ...List.generate(themes.length, (index) {
                final item = themes[index];
                final isSelected = index == _selectedThemeIndex;
                return InkWell(
                  onTap: () {
                    HapticFeedback.selectionClick();
                    setState(() {
                      _selectedThemeIndex = index;
                    });
                    Navigator.pop(sheetContext);
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 22,
                      vertical: 9,
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 54,
                          height: 42,
                          padding: const EdgeInsets.all(6),
                          decoration: BoxDecoration(
                            color: item.backgroundColor,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: item.accentColor.withValues(alpha: 0.24),
                            ),
                          ),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Align(
                                alignment: Alignment.centerRight,
                                child: Container(
                                  width: 22,
                                  height: 8,
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      colors: item.myBubbleGradient,
                                    ),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                ),
                              ),
                              Align(
                                alignment: Alignment.centerLeft,
                                child: Container(
                                  width: 18,
                                  height: 8,
                                  decoration: BoxDecoration(
                                    color: item.partnerBubbleColor,
                                    borderRadius: BorderRadius.circular(6),
                                    border: Border.all(
                                      color: item.accentColor.withValues(
                                        alpha: 0.14,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Text(
                            item.name,
                            style: Theme.of(sheetContext).textTheme.titleMedium
                                ?.copyWith(
                                  color: isSelected ? item.accentColor : _ink,
                                ),
                          ),
                        ),
                        if (isSelected)
                          Icon(Icons.check_circle, color: item.accentColor),
                      ],
                    ),
                  ),
                );
              }),
            ],
          ),
        ),
      ),
    );
  }

  String _formatDisappearing(int seconds) {
    if (seconds % 3600 == 0) return '${seconds ~/ 3600}h';
    if (seconds % 60 == 0) return '${seconds ~/ 60}m';
    return '${seconds}s';
  }

  void _showDisappearingOptions() {
    const options = <MapEntry<String, int?>>[
      MapEntry('Off (Keep messages)', null),
      MapEntry('30 seconds', 30),
      MapEntry('5 minutes', 300),
      MapEntry('1 hour', 3600),
    ];

    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetContext) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(0, 10, 0, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _sheetHandle(),
              Padding(
                padding: const EdgeInsets.fromLTRB(22, 16, 22, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Disappearing messages',
                      style: Theme.of(sheetContext).textTheme.titleLarge,
                    ),
                    const SizedBox(height: 3),
                    Text(
                      'New messages clear themselves here and on the other phone',
                      style: Theme.of(sheetContext).textTheme.bodySmall
                          ?.copyWith(color: _sub),
                    ),
                  ],
                ),
              ),
              ...options.map((opt) {
                final selected = _disappearingSeconds == opt.value;
                return InkWell(
                  onTap: () {
                    HapticFeedback.selectionClick();
                    setState(() {
                      _disappearingSeconds = opt.value;
                    });
                    // Persist so leaving the chat doesn't reset the timer.
                    _firebase.setDisappearingSeconds(opt.value);
                    Navigator.pop(sheetContext);
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 22,
                      vertical: 10,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          selected ? Icons.check_circle : Icons.circle_outlined,
                          color: selected ? chatGreen : _sub,
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Text(
                            opt.key,
                            style: Theme.of(sheetContext).textTheme.titleMedium
                                ?.copyWith(color: selected ? chatGreen : _ink),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }),
            ],
          ),
        ),
      ),
    );
  }

  /// The little grabber every sheet carries, so the sheets read as one family.
  Widget _sheetHandle() => Center(
    child: Container(
      width: 40,
      height: 4,
      decoration: BoxDecoration(
        color: Colors.black12,
        borderRadius: BorderRadius.circular(4),
      ),
    ),
  );

  void _showRoomInfoDialog() {
    final code = _firebase.getShortCode();
    showDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: _theme.appBarColor,
        title: const Row(
          children: [
            Icon(Icons.verified_user, color: chatGreen),
            SizedBox(width: 8),
            Text('Secret Room Info'),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Room ID (not an invite):',
              style: TextStyle(color: _sub, fontSize: 12),
            ),
            const SizedBox(height: 4),
            Row(
              children: [
                Text(
                  code.isEmpty ? 'UNPAIRED' : code,
                  style: const TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 4,
                    color: chatGreen,
                  ),
                ),
                const Spacer(),
                IconButton(
                  icon: const Icon(Icons.copy, size: 20),
                  tooltip: 'Copy room ID',
                  onPressed: code.isEmpty
                      ? null
                      : () {
                          Clipboard.setData(ClipboardData(text: code));
                          AppToast.show(
                            context,
                            'Room ID copied',
                            kind: AppToastKind.success,
                            duration: const Duration(seconds: 1),
                          );
                        },
                ),
              ],
            ),
            const SizedBox(height: 12),
            const Text(
              'Only the full secure invite from Pair Device can add a member.',
              style: TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 8),
            const Text(
              'Encryption: AES-256-GCM (Per-message random nonce)',
              style: TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 6),
            Text(
              'Partner Status: ${_isPartnerOnline ? "Online now" : (_partnerLastSeen.isEmpty ? "Offline" : "Last seen $_partnerLastSeen")}',
              style: const TextStyle(fontSize: 13),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('CLOSE'),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmClearChat() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Clear Secret Chat?'),
        content: const Text(
          'This will permanently delete all messages in this room for both phones.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('CANCEL'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text(
              'CLEAR ALL',
              style: TextStyle(color: Colors.redAccent),
            ),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      final room = _firebase.getShortCode();
      await _firebase.clearAllMessages();
      MediaCacheService().clearRoomImages(room);
    }
  }

  void _openFullScreenImage(String imageUrl) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => Scaffold(
          backgroundColor: Colors.black,
          appBar: AppBar(
            backgroundColor: Colors.black,
            // The viewer is always black, in both themes — white is the only
            // foreground that reads on it.
            foregroundColor: Colors.white,
            title: const Text('Encrypted Photo'),
          ),
          body: Center(
            child: InteractiveViewer(
              minScale: 0.8,
              maxScale: 4.0,
              child: CachedChatImage(
                imageUrl: imageUrl,
                roomId: _firebase.getShortCode(),
                fit: BoxFit.contain,
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<ChatMessage> get _filteredMessages {
    if (_searchQuery.trim().isEmpty) return _messages;
    final query = _searchQuery.trim().toLowerCase();
    return _messages
        .where((m) => (m.text ?? '').toLowerCase().contains(query))
        .toList();
  }

  String _statusSubtitle() {
    if (_isPartnerTyping) return 'typing...';
    if (_isPartnerOnline) return 'online';
    if (_partnerLastSeen.isNotEmpty) return 'Last seen $_partnerLastSeen';
    return 'Tap menu for contact info';
  }

  @override
  Widget build(BuildContext context) {
    final displayedMessages = _filteredMessages;
    final hasTypedText = _messageController.text.trim().isNotEmpty;
    final activeRomanticEffect = _activeRomanticEffect;
    final romanticEffectSequence = _romanticEffectSequence;

    return PopScope(
      canPop: !_showEmojiPicker && !_showStickerKeyboard,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) {
          setState(() {
            _showEmojiPicker = false;
            _showStickerKeyboard = false;
          });
        }
      },
      child: Scaffold(
        backgroundColor: _theme.backgroundColor,
        appBar: AppBar(
          backgroundColor: _theme.appBarColor,
          foregroundColor: _ink,
          titleSpacing: 0,
          title: _isSearching
              ? TextField(
                  controller: _searchController,
                  autofocus: true,
                  style: TextStyle(color: _ink),
                  decoration: InputDecoration(
                    hintText: 'Search messages…',
                    hintStyle: TextStyle(color: _sub),
                    border: InputBorder.none,
                  ),
                  onChanged: (value) => setState(() => _searchQuery = value),
                )
              : GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onDoubleTap: _quickHide,
                  child: Row(
                    children: [
                      Stack(
                        children: [
                          // The list's avatar flies into this one (see the
                          // matching Hero on the chat rows).
                          Hero(
                            tag: 'chat-avatar-${_firebase.getShortCode()}',
                            child: ProfileAvatar(
                              photo: widget.contactPhoto,
                              radius: 20,
                            ),
                          ),
                          Positioned(
                            right: 0,
                            bottom: 0,
                            child: Container(
                              width: 10,
                              height: 10,
                              decoration: BoxDecoration(
                                color: _isPartnerOnline
                                    ? Colors.greenAccent
                                    : _sub,
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: _theme.appBarColor,
                                  width: 1.5,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    widget.contactName,
                                    style: TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.w600,
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                if (_disappearingSeconds != null) ...[
                                  const SizedBox(width: 6),
                                  const Icon(
                                    Icons.timer,
                                    size: 14,
                                    color: Colors.orangeAccent,
                                  ),
                                ],
                              ],
                            ),
                            if (_isPartnerTyping)
                              TypingDots()
                            else
                              Text(
                                _statusSubtitle(),
                                style: TextStyle(
                                  fontSize: 12,
                                  color: _isPartnerOnline
                                      ? Colors.greenAccent
                                      : _sub,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
          actions: [
            IconButton(
              tooltip: 'Video call',
              icon: const Icon(Icons.videocam_outlined),
              onPressed: () {
                _isShowingCall = true;
                Navigator.push(
                  context,
                  messagingRoute(
                    CallScreen(isVideo: true, contactName: widget.contactName),
                  ),
                ).whenComplete(() {
                  _isShowingCall = false;
                });
              },
            ),
            IconButton(
              tooltip: 'Voice call',
              icon: const Icon(Icons.call_outlined),
              onPressed: _showCallOptions,
            ),
            IconButton(
              tooltip: 'More options',
              icon: const Icon(Icons.more_vert),
              onPressed: _showChatOptions,
            ),
          ],
        ),
        body: CustomPaint(
          painter: ChatWallpaper(
            line: MessagingPalette.isDark(context)
                ? const Color(0xFF15212B)
                : const Color(0xFFE4DED2),
          ),
          child: Column(
            children: [
              if (_searchQuery.trim().isNotEmpty)
                _buildSearchBanner(displayedMessages.length),
              Expanded(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    displayedMessages.isEmpty && _outgoing.isEmpty
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(32),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    width: 88,
                                    height: 88,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: chatGreen.withValues(alpha: 0.08),
                                    ),
                                    child: Icon(
                                      _searchQuery.isNotEmpty
                                          ? Icons.search_off
                                          : Icons.lock_outline,
                                      size: 38,
                                      color: chatGreen,
                                    ),
                                  ),
                                  const SizedBox(height: 20),
                                  Text(
                                    _searchQuery.isNotEmpty
                                        ? 'No matching messages found'
                                        : 'Start a secret conversation',
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(
                                      fontSize: 18,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  Text(
                                    'Only your paired conversation appears here',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      height: 1.35,
                                      color: _sub,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          )
                        : ListView.builder(
                            controller: _scrollController,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 12,
                            ),
                            itemCount:
                                displayedMessages.length + _outgoing.length,
                            itemBuilder: (context, index) {
                              if (index >= displayedMessages.length) {
                                final pending =
                                    _outgoing[index - displayedMessages.length];
                                return ChatPendingBubble(
                                  pending: pending,
                                  ink: _ink,
                                  sub: _sub,
                                  theme: _theme,
                                  onRetry: () => _retryPending(pending),
                                  onRemove: () => _removePending(pending),
                                );
                              }
                              final message = displayedMessages[index];
                              final prevMessage = index > 0
                                  ? displayedMessages[index - 1]
                                  : null;
                              final showDateHeader =
                                  prevMessage == null ||
                                  !_isSameDay(
                                    prevMessage.timestamp,
                                    message.timestamp,
                                  );
                              return Column(
                                children: [
                                  if (showDateHeader)
                                    _buildDateSeparator(message.timestamp),
                                  ChatBubble(
                                    message: message,
                                    theme: _theme,
                                    ink: _ink,
                                    sub: _sub,
                                    roomId: _firebase.getShortCode(),
                                    isPlayingVoice:
                                        _playingMessageId == message.id,
                                    voiceProgress: _voiceProgress,
                                    isArriving: message.id == _freshMessageId,
                                    arrivalAnimation: _messageAnimController,
                                    searchQuery: _searchQuery,
                                    onLongPress: () {
                                      HapticFeedback.mediumImpact();
                                      _showMessageActions(message);
                                    },
                                    onReplySwipe: () =>
                                        setState(() => _replyingTo = message),
                                    onPlayVoice: () =>
                                        _togglePlayVoiceNote(message),
                                    onCall: (isVideo) =>
                                        _showCallOptions(isVideo: isVideo),
                                    onViewImage: () =>
                                        _openFullScreenImage(
                                          message.imageUrl!,
                                        ),
                                    onMessageActions: () =>
                                        _showMessageActions(message),
                                  ),
                                ],
                              );
                            },
                          ),
                    if (activeRomanticEffect != null)
                      Positioned.fill(
                        child: RomanticEffectOverlay(
                          key: ValueKey(romanticEffectSequence),
                          effect: activeRomanticEffect,
                          onFinished: () {
                            if (!mounted ||
                                _romanticEffectSequence !=
                                    romanticEffectSequence) {
                              return;
                            }
                            setState(() => _activeRomanticEffect = null);
                          },
                        ),
                      ),
                  ],
                ),
              ),
              ChatComposer(
                messageController: _messageController,
                showEmojiPicker: _showEmojiPicker,
                showStickerKeyboard: _showStickerKeyboard,
                isRecordingVoice: _isRecordingVoice,
                recordingSeconds: _recordingSeconds,
                micCancelArmed: _micCancelArmed,
                theme: _theme,
                ink: _ink,
                sub: _sub,
                replyingTo: _replyingTo,
                onInputChanged: _onInputChanged,
                onContentInserted: _handleKeyboardContent,
                onMicPointerDown: _onMicPointerDown,
                onMicPointerMove: _onMicPointerMove,
                onMicPointerUp: _onMicPointerUp,
                onMicPointerCancel: _onMicPointerCancel,
                onSendText: (text) => _sendMessage(text: text),
                onToggleEmoji: () {
                  FocusScope.of(context).unfocus();
                  setState(() {
                    _showStickerKeyboard = false;
                    _showEmojiPicker = !_showEmojiPicker;
                  });
                },
                onShowEmoji: () {
                  setState(() {
                    _showEmojiPicker = true;
                    _showStickerKeyboard = false;
                  });
                },
                onShowStickers: () {
                  setState(() {
                    _showEmojiPicker = false;
                    _showStickerKeyboard = true;
                  });
                },
                onCloseKeyboard: () {
                  setState(() {
                    _showEmojiPicker = false;
                    _showStickerKeyboard = false;
                  });
                },
                onAttachPhoto: _showImageOptions,
                onTakePhoto: _takePhoto,
                onStickerSelected: (emoji) =>
                    _sendMessage(text: 'sticker:v1:$emoji'),
                onCancelReply: () => setState(() => _replyingTo = null),
                onTextFieldTap: () => setState(() {
                  _showEmojiPicker = false;
                  _showStickerKeyboard = false;
                }),
              ),
            ],
          ),
        ),
      ),
    );
  }

  bool _isSameDay(DateTime a, DateTime b) {
    return a.year == b.year && a.month == b.month && a.day == b.day;
  }

  Widget _buildDateSeparator(DateTime date) {
    final now = DateTime.now();
    String label;
    if (_isSameDay(date, now)) {
      label = 'Today';
    } else if (_isSameDay(date, now.subtract(const Duration(days: 1)))) {
      label = 'Yesterday';
    } else {
      label =
          '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year}';
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        decoration: BoxDecoration(
          color: _theme.appBarColor,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(label, style: TextStyle(fontSize: 11, color: _sub)),
      ),
    );
  }

  /// The slim band above the list while searching: how many matched.
  Widget _buildSearchBanner(int matches) {
    final palette = MessagingPalette.of(context);
    return Container(
      width: double.infinity,
      color: palette.card,
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Center(
        child: Text(
          matches == 1 ? '1 match' : '$matches matches',
          style: TextStyle(fontSize: 12.5, color: palette.sub),
        ),
      ),
    );
  }
}
