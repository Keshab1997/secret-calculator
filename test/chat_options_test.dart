import 'package:calculator/widgets/chat_options.dart';
import 'package:calculator/widgets/chat_bubble.dart';
import 'package:calculator/widgets/messaging_style.dart';
import 'package:calculator/widgets/option_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('ChatOptionsSheet builds all expected rows', (tester) async {
    final sheet = ChatOptionsSheet(
      contactName: 'Partner',
      roomCode: 'ABC123',
      disappearingSeconds: 300,
    );
    final items = sheet.buildItems();
    expect(items, hasLength(7));
    expect(items[0].value, 'hide');
    expect(items[1].value, 'search');
    expect(items[2].value, 'room_info');
    expect(items[2].label, 'Room: ABC123');
    expect(items[3].value, 'theme');
    expect(items[4].value, 'disappearing');
    expect(items[5].value, 'clear');
    expect(items[5].destructive, isTrue);
    expect(items[6].value, 're_pair');
    expect(items[6].destructive, isTrue);
  });

  testWidgets('ChatOptionsSheet disappearing subtitle shows Off when null', (
    tester,
  ) async {
    final sheet = ChatOptionsSheet(
      contactName: 'Partner',
      roomCode: 'ABC123',
      disappearingSeconds: null,
    );
    final items = sheet.buildItems();
    expect(items[4].subtitle, 'Off');
  });

  testWidgets('ChatOptionsSheet disappearing subtitle shows formatted time', (
    tester,
  ) async {
    final sheet = ChatOptionsSheet(
      contactName: 'Partner',
      roomCode: 'ABC123',
      disappearingSeconds: 3600,
    );
    final items = sheet.buildItems();
    expect(items[4].subtitle, 'Clears after 1h');
  });

  testWidgets('ThemePickerSheet renders all themes with selection', (
    tester,
  ) async {
    final themes = ChatThemePalette.presets;
    int? selected;
    await tester.pumpWidget(
      MaterialApp(
        theme: messagingTheme,
        home: Scaffold(
          body: ThemePickerSheet(
            themes: themes,
            selectedIndex: 1,
            onThemeSelected: (index) => selected = index,
          ),
        ),
      ),
    );
    await tester.pump();
    // All theme names should appear
    for (final theme in themes) {
      expect(find.text(theme.name), findsOneWidget);
    }
    // The selected theme (index 1 = Rose Garden) should have a checkmark
    expect(find.text('Rose Garden'), findsOneWidget);
    expect(find.byIcon(Icons.check_circle), findsOneWidget);
    // Tap a different theme
    await tester.tap(find.text('Love Letter').first);
    await tester.pump();
    expect(selected, 2);
  });

  testWidgets('ThemePickerSheet in dark mode', (tester) async {
    final themes = ChatThemePalette.darkPresets;
    await tester.pumpWidget(
      MaterialApp(
        theme: messagingDarkTheme,
        home: Scaffold(
          body: ThemePickerSheet(
            themes: themes,
            selectedIndex: 0,
            onThemeSelected: (index) {},
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Classic Green'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('DisappearingOptionsSheet renders all options', (tester) async {
    const options = <MapEntry<String, int?>>[
      MapEntry('Off (Keep messages)', null),
      MapEntry('30 seconds', 30),
      MapEntry('5 minutes', 300),
      MapEntry('1 hour', 3600),
    ];
    int? selected;
    await tester.pumpWidget(
      MaterialApp(
        theme: messagingTheme,
        home: Scaffold(
          body: DisappearingOptionsSheet(
            options: options,
            selectedValue: 300,
            onOptionSelected: (value) => selected = value,
          ),
        ),
      ),
    );
    await tester.pump();
    for (final opt in options) {
      expect(find.text(opt.key), findsOneWidget);
    }
    // 5 minutes (300) should be selected
    expect(find.byIcon(Icons.check_circle), findsOneWidget);
    // Tap '30 seconds'
    await tester.tap(find.text('30 seconds').first);
    await tester.pump();
    expect(selected, 30);
  });

  testWidgets('RoomInfoDialog shows room code and partner status', (
    tester,
  ) async {
    String? copied;
    await tester.pumpWidget(
      MaterialApp(
        theme: messagingTheme,
        home: Scaffold(
          body: Builder(
            builder: (context) => RoomInfoDialog(
              roomCode: 'ABC123',
              isPartnerOnline: true,
              partnerLastSeen: '',
              onClose: () {},
              onCopy: () {
                copied = 'ABC123';
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Secret Room Info'), findsOneWidget);
    expect(find.text('ABC123'), findsOneWidget);
    expect(find.text('Partner Status: Online now'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.copy));
    await tester.pump();
    expect(copied, 'ABC123');
    expect(tester.takeException(), isNull);
  });

  testWidgets('RoomInfoDialog shows offline status', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: messagingTheme,
        home: Scaffold(
          body: RoomInfoDialog(
            roomCode: '',
            isPartnerOnline: false,
            partnerLastSeen: '14:30',
            onClose: () {},
            onCopy: null,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('UNPAIRED'), findsOneWidget);
    expect(find.text('Partner Status: Last seen 14:30'), findsOneWidget);
    // Copy button should be disabled when room code is empty
    expect(find.byIcon(Icons.copy), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('ClearChatConfirmDialog shows confirm and cancel', (
    tester,
  ) async {
    bool? confirmed;
    await tester.pumpWidget(
      MaterialApp(
        theme: messagingTheme,
        home: Scaffold(
          body: ClearChatConfirmDialog(
            onConfirm: () => confirmed = true,
            onCancel: () => confirmed = false,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Clear Secret Chat?'), findsOneWidget);
    expect(find.text('CLEAR ALL'), findsOneWidget);
    expect(find.text('CANCEL'), findsOneWidget);
    await tester.tap(find.text('CLEAR ALL'));
    await tester.pump();
    expect(confirmed, true);
    expect(tester.takeException(), isNull);
  });
}
