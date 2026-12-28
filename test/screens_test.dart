import 'dart:math' as math;

import 'package:astro_workflow/app_state.dart';
import 'package:astro_workflow/engine/img.dart';
import 'package:astro_workflow/ui/home.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// A small stretched photo: red nebula, noise, white stars.
Img photo() {
  const w = 240, h = 360;
  final r = math.Random(2), im = Img.blank(w, h, 3);
  for (var i = 0; i < im.n; i++) {
    final x = i % w - 120, y = i ~/ w - 180;
    final neb = 0.5 * math.exp(-(x * x + y * y) / 5000);
    for (var k = 0; k < 3; k++) {
      im.p[k][i] = 0.15 + neb * (k == 0 ? 1 : 0.3) + r.nextDouble() * 0.02;
    }
  }
  for (var s = 0; s < 20; s++) {
    final o = (10 + r.nextInt(h - 20)) * w + 10 + r.nextInt(w - 20);
    for (final p in im.p) {
      p[o] = 0.95;
      p[o + 1] = p[o - 1] = p[o + w] = p[o - w] = 0.6;
    }
  }
  return im;
}

void main() {
  for (final size in const [Size(360, 740), Size(412, 915), Size(1400, 900)]) {
    testWidgets('every screen fits at ${size.width}', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final state = AppState();
      addTearDown(state.dispose);
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(brightness: Brightness.dark),
        home: ListenableBuilder(
          listenable: state,
          builder: (_, _) => HomePage(state: state),
        ),
      ));

      // Lets the real background work finish, then draws the result.
      Future<void> settle() async {
        for (var quiet = 0, i = 0; quiet < 4 && i < 1200; i++) {
          await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 50)));
          await tester.pump(const Duration(milliseconds: 300));
          quiet = state.working || state.previewing ? 0 : quiet + 1;
        }
        expect(state.error, isNull);
        expect(tester.takeException(), isNull);
      }

      await tester.runAsync(() => state.openPixels(photo(), 'test photo'));
      await settle();
      expect(state.easyReady, isTrue);
      expect(find.text('Choose colours'), findsOneWidget);
      expect(find.text('Save photo'), findsOneWidget);
      expect(state.after, isNotNull);

      await tester.ensureVisible(find.text('More palettes'));
      await tester.pump();
      await tester.tap(find.text('More palettes'));
      await settle();
      expect(find.text('Fewer palettes'), findsOneWidget);
      state.setEasy('palette', 2);
      await settle();
      expect(state.easyValues['palette'], 2);

      await tester.runAsync(() async => state.adjustSteps());
      await settle();
      expect(state.easy, isFalse);
      for (var i = 0; i <= state.lastStep; i++) {
        state.goTo(i);
        await settle();
        expect(state.step, i);
      }
      expect(find.text('Save'), findsWidgets);
      await tester.pumpWidget(const SizedBox());
    }, timeout: const Timeout(Duration(minutes: 5)));
  }
}
