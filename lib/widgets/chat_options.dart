import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../widgets/app_toast.dart';
import '../widgets/chat_bubble.dart';
import '../widgets/messaging_style.dart';
import '../widgets/option_sheet.dart';

/// Builds the option-sheet item list for the chat overflow menu. Stateless:
/// it only describes the rows; ChatScreen owns the tap handling, state,
/// navigation, persistence and Firebase calls.
class ChatOptionsSheet {
  final String contactName;
  final String roomCode;
  final int? disappearingSeconds;

  const ChatOptionsSheet({
    required this.contactName,
    required this.roomCode,
    required this.disappearingSeconds,
  });

  /// The subtitle for the disappearing-messages row.
  String _disappearingSubtitle() {
    if (disappearingSeconds == null) return 'Off';
    return 'Clears after ${_formatDisappearing(disappearingSeconds!)}';
  }

  List<OptionSheetItem> buildItems() => [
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
          label: 'Room: $roomCode',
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
          subtitle: _disappearingSubtitle(),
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
      ];
}

/// The theme-picker bottom-sheet content. Stateless: the caller passes the
/// available themes and the selected index, and taps are reported via
/// [onThemeSelected]. ChatScreen owns state, `setState` and navigation.
class ThemePickerSheet extends StatelessWidget {
  final List<ChatThemePalette> themes;
  final int selectedIndex;
  final void Function(int index) onThemeSelected;

  const ThemePickerSheet({
    super.key,
    required this.themes,
    required this.selectedIndex,
    required this.onThemeSelected,
  });

  @override
  Widget build(BuildContext context) {
    final darkMode = MessagingPalette.isDark(context);
    return SafeArea(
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
                style: Theme.of(context).textTheme.titleLarge,
              ),
            ),
            ...List.generate(themes.length, (index) {
              final item = themes[index];
              final isSelected = index == selectedIndex;
              return InkWell(
                onTap: () {
                  HapticFeedback.selectionClick();
                  onThemeSelected(index);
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
                          style: Theme.of(context).textTheme.titleMedium
                              ?.copyWith(
                                color: isSelected ? item.accentColor : null,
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
    );
  }
}

/// The disappearing-message options bottom-sheet content. Stateless: the
/// caller passes the options and selected value, and taps are reported via
/// [onOptionSelected]. ChatScreen owns state, `setState`, persistence and
/// navigation.
class DisappearingOptionsSheet extends StatelessWidget {
  final List<MapEntry<String, int?>> options;
  final int? selectedValue;
  final void Function(int? value) onOptionSelected;

  const DisappearingOptionsSheet({
    super.key,
    required this.options,
    required this.selectedValue,
    required this.onOptionSelected,
  });

  @override
  Widget build(BuildContext context) {
    return SafeArea(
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
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 3),
                  Text(
                    'New messages clear themselves here and on the other phone',
                    style: Theme.of(context).textTheme.bodySmall
                        ?.copyWith(color: MessagingPalette.of(context).sub),
                  ),
                ],
              ),
            ),
            ...options.map((opt) {
              final selected = selectedValue == opt.value;
              return InkWell(
                onTap: () {
                  HapticFeedback.selectionClick();
                  onOptionSelected(opt.value);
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
                        color: selected ? chatGreen : null,
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Text(
                          opt.key,
                          style: Theme.of(context).textTheme.titleMedium
                              ?.copyWith(
                                color: selected ? chatGreen : null,
                              ),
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
    );
  }
}

/// The secret-room info alert-dialog content. Stateless: the caller passes
/// the room code, partner online status and last-seen, and taps are reported
/// via [onClose] and [onCopy]. ChatScreen owns Firebase access, clipboard
/// writes and navigation.
class RoomInfoDialog extends StatelessWidget {
  final String roomCode;
  final bool isPartnerOnline;
  final String partnerLastSeen;
  final VoidCallback onClose;
  final VoidCallback? onCopy;

  const RoomInfoDialog({
    super.key,
    required this.roomCode,
    required this.isPartnerOnline,
    required this.partnerLastSeen,
    required this.onClose,
    this.onCopy,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = MessagingPalette.isDark(context);
    return AlertDialog(
      backgroundColor: isDark ? const Color(0xFF111B21) : null,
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
            style: TextStyle(color: null, fontSize: 12),
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              Text(
                roomCode.isEmpty ? 'UNPAIRED' : roomCode,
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
                onPressed: onCopy,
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
            'Partner Status: ${isPartnerOnline ? 'Online now' : (partnerLastSeen.isEmpty ? 'Offline' : 'Last seen $partnerLastSeen')}',
            style: const TextStyle(fontSize: 13),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: onClose,
          child: const Text('CLOSE'),
        ),
      ],
    );
  }
}

/// The clear-chat confirmation alert-dialog content. Stateless: the caller
/// passes the confirm/cancel callbacks. ChatScreen owns the destructive
/// action (Firebase message deletion, media-cache clearing) and navigation.
class ClearChatConfirmDialog extends StatelessWidget {
  final VoidCallback onConfirm;
  final VoidCallback onCancel;

  const ClearChatConfirmDialog({
    super.key,
    required this.onConfirm,
    required this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Clear Secret Chat?'),
      content: const Text(
        'This will permanently delete all messages in this room for both phones.',
      ),
      actions: [
        TextButton(
          onPressed: onCancel,
          child: const Text('CANCEL'),
        ),
        TextButton(
          onPressed: onConfirm,
          child: const Text(
            'CLEAR ALL',
            style: TextStyle(color: Colors.redAccent),
          ),
        ),
      ],
    );
  }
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

/// Formats a disappearing duration as `30s`, `5m`, `1h`.
String _formatDisappearing(int seconds) {
  if (seconds % 3600 == 0) return '${seconds ~/ 3600}h';
  if (seconds % 60 == 0) return '${seconds ~/ 60}m';
  return '${seconds}s';
}
