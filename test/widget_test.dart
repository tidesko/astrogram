import 'package:astro_workflow/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final size in const [Size(390, 844), Size(1400, 900)]) {
    testWidgets('starts in easy mode at ${size.width}', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(const AstroApp());
      expect(find.text('Open photo'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
