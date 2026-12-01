import 'package:calculator/widgets/chat_bubble.dart' as bubble;
import 'package:calculator/widgets/chat_voice_note.dart';
import 'package:calculator/widgets/messaging_style.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget buildNote({
  String messageId = 'note-1',
  bool isPlaying = false,
  double progress = 0,
  int durationSeconds = 2,
  Color ink = Colors.white,
  VoidCallback? onPlayPause,
}) {
  return MaterialApp(
    theme: messagingTheme,
    home: Scaffold(
      backgroundColor: Colors.black,
      body: Center(
        child: ChatVoiceNote(
          messageId: messageId,
          isPlaying: isPlaying,
          progress: progress,
          durationSeconds: durationSeconds,
          ink: ink,
          onPlayPause: onPlayPause ?? () {},
        ),
      ),
    ),
  );
}

int greenBarCount(WidgetTester tester) => tester
    .widgetList<Container>(find.byType(Container))
    .where(
      (container) =>
          container.decoration is BoxDecoration &&
          (container.decoration as BoxDecoration).color == chatGreen,
    )
    .length;

void main() {
  testWidgets('idle note shows the total duration and a play affordance', (
    tester,
  ) async {
    await tester.pumpWidget(buildNote());
    expect(find.text('0:02'), findsOneWidget);
    expect(find.textContaining('/'), findsNothing);
    expect(find.byIcon(Icons.play_arrow), findsOneWidget);
    expect(find.byIcon(Icons.pause), findsNothing);
    expect(greenBarCount(tester), 0);
  });

  testWidgets('playing note shows elapsed over total with a pause affordance', (
    tester,
  ) async {
    await tester.pumpWidget(
      buildNote(isPlaying: true, progress: 0.5, durationSeconds: 4),
    );
    expect(find.text('0:02 / 0:04'), findsOneWidget);
    expect(find.byIcon(Icons.pause), findsOneWidget);
    expect(find.byIcon(Icons.play_arrow), findsNothing);
  });

  testWidgets('clock formats minutes and seconds past a minute', (
    tester,
  ) async {
    await tester.pumpWidget(buildNote(durationSeconds: 75));
    expect(find.text('1:15'), findsOneWidget);

    await tester.pumpWidget(
      buildNote(isPlaying: true, progress: 0.4, durationSeconds: 75),
    );
    expect(find.text('0:30 / 1:15'), findsOneWidget);
  });

  testWidgets('tapping the play/pause button reports the callback', (
    tester,
  ) async {
    var taps = 0;
    await tester.pumpWidget(buildNote(onPlayPause: () => taps++));
    await tester.tap(find.byIcon(Icons.play_arrow));
    await tester.pump();
    expect(taps, 1);

    await tester.pumpWidget(
      buildNote(isPlaying: true, onPlayPause: () => taps++),
    );
    await tester.tap(find.byIcon(Icons.pause));
    await tester.pump();
    expect(taps, 2);
  });

  testWidgets('semantics label tracks the playback state', (tester) async {
    await tester.pumpWidget(buildNote());
    expect(
      tester.widget<Semantics>(
        find.byWidgetPredicate(
          (widget) =>
              widget is Semantics &&
              widget.properties.label == 'Play voice note',
        ),
      ),
      isNotNull,
    );

    await tester.pumpWidget(buildNote(isPlaying: true));
    expect(
      tester.widget<Semantics>(
        find.byWidgetPredicate(
          (widget) =>
              widget is Semantics &&
              widget.properties.label == 'Pause voice note',
        ),
      ),
      isNotNull,
    );
  });

  testWidgets('played bars fill with the accent green up to the progress', (
    tester,
  ) async {
    await tester.pumpWidget(
      buildNote(isPlaying: true, progress: 0.5, durationSeconds: 4),
    );
    // 24 bars; bars with i / 24 <= 0.5 fill → i <= 12 → 13 green bars.
    expect(greenBarCount(tester), 13);

    await tester.pumpWidget(
      buildNote(isPlaying: true, progress: 1, durationSeconds: 4),
    );
    expect(greenBarCount(tester), 24);
  });

  testWidgets('idle bars stay unfilled even when a progress is passed', (
    tester,
  ) async {
    await tester.pumpWidget(
      buildNote(isPlaying: false, progress: 0.9, durationSeconds: 4),
    );
    expect(greenBarCount(tester), 0);
  });

  test('voiceWaveformHeights stays deterministic and bounded', () {
    expect(
      voiceWaveformHeights('note-1'),
      equals(voiceWaveformHeights('note-1')),
    );
    expect(voiceWaveformHeights('x', barCount: 40), hasLength(40));
    for (final value in voiceWaveformHeights('note-1')) {
      expect(value, greaterThanOrEqualTo(0.25));
      expect(value, lessThanOrEqualTo(1.0));
    }
  });

  test('chat_bubble re-exports voiceWaveformHeights for existing imports', () {
    // chat_screen.dart re-exports voiceWaveformHeights via chat_bubble.dart;
    // the compatibility shim must keep resolving to the same function.
    expect(
      bubble.voiceWaveformHeights('note-1'),
      equals(voiceWaveformHeights('note-1')),
    );
  });
}
