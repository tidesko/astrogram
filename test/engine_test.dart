import 'dart:io';
import 'dart:math' as math;

import 'package:astro_workflow/engine/codecs.dart';
import 'package:astro_workflow/engine/img.dart';
import 'package:astro_workflow/engine/neural.dart';
import 'package:astro_workflow/engine/processes.dart';
import 'package:flutter_test/flutter_test.dart';

/// Sky with a gradient, a red nebula, noise and a few white stars.
Img sample({double level = 1}) {
  const w = 200, h = 300;
  final r = math.Random(1), im = Img.blank(w, h, 3);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final d = math.pow((x - 100) / 50, 2) + math.pow((y - 150) / 70, 2);
      final neb = 0.3 * math.exp(-d);
      for (var k = 0; k < 3; k++) {
        im.p[k][y * w + x] = level *
            (0.1 + 0.05 * x / w + neb * (k == 0 ? 1 : 0.2) + r.nextDouble() * 0.01);
      }
    }
  }
  for (var s = 0; s < 25; s++) {
    final cx = 12 + r.nextInt(w - 24), cy = 12 + r.nextInt(h - 24);
    for (var j = -5; j <= 5; j++) {
      for (var i = -5; i <= 5; i++) {
        for (var k = 0; k < 3; k++) {
          final o = (cy + j) * w + cx + i;
          im.p[k][o] = math.min(
              0.94, im.p[k][o] + 0.7 * level * math.exp(-(i * i + j * j) / 3));
        }
      }
    }
  }
  return im;
}

double maxDiff(Img a, Img b) {
  var m = 0.0;
  for (var k = 0; k < a.c; k++) {
    for (var i = 0; i < a.n; i++) {
      m = math.max(m, (a.p[k][i] - b.p[k][i]).abs());
    }
  }
  return m;
}

void main() {
  test('lossless formats survive a round trip', () {
    final im = sample();
    expect(maxDiff(decodeAstro(encodeFits(im))!, im), 0);
    expect(maxDiff(decodeAstro(encodeTiff16(im))!, im), lessThan(2e-5));
    expect(maxDiff(decodeAstro(encodePng(im, deep: true))!, im), lessThan(2e-5));
  });

  test('separating and recombining stars restores the image', () {
    final d = Doc(sample(), linear: false);
    final p = procById('separate');
    final s = runProcess('separate', d, p.defaults(d));
    expect(s.stars, isNotNull);
    final r = runProcess('recombine', s, {'opacity': 1, 'neutral': 0});
    expect(maxDiff(r.img, d.img), lessThan(1e-3));
  });

  test('stretch puts the background at the requested level', () {
    final d = Doc(sample(level: 0.05));
    final p = procById('stretch');
    for (final mode in [0.0, 1.0, 2.0]) {
      final r = runProcess(
          'stretch', d, {...p.defaults(d), 'mode': mode, 'target': 0.2});
      expect(Stats.of(r.img.intensity()).median, closeTo(0.2, 0.04));
      expect(r.linear, isFalse);
    }
  });

  test('neural networks load and keep the image size', () async {
    final ai = AiModels(File('assets/models/stars.bin').readAsBytesSync(),
        File('assets/models/denoise.bin').readAsBytesSync());
    final d = Doc(sample(), linear: false);
    for (final id in ['denoise', 'separate']) {
      final r = await runStep(id, d, procById(id).defaults(d), ai: ai);
      expect(r.img.n, d.img.n);
      expect(maxDiff(r.img, d.img), lessThan(1));
    }
  });

  test('highlights, whites and blacks move the right tones', () {
    // Bright enough to contain real highlights.
    final d = Doc(sample(level: 2), linear: false), p = procById('finish');
    double at(Doc x, double q) {
      final s = x.img.intensity().toList()..sort();
      return s[(s.length * q).floor()];
    }

    Doc run(Map<String, double> o) =>
        runProcess('finish', d, {...p.defaults(d), ...o});
    final base = run({});
    expect(at(run({'high': -1}), 0.995), lessThan(at(base, 0.995) - 0.03));
    expect(at(run({'high': -1}), 0.1), closeTo(at(base, 0.1), 0.01));
    expect(at(base, 0.995), lessThan(at(run({'white': 1}), 0.995) - 0.03));
    expect(at(run({'white': -1}), 0.995), lessThan(at(base, 0.995) - 0.03));
    expect(at(run({'black': -1}), 0.1), lessThan(at(base, 0.1) - 0.03));
    expect(at(base, 0.1), lessThan(at(run({'black': 1}), 0.1) - 0.03));
  });

  test('galaxies and nebulae are told apart', () {
    expect(looksBroadband(Doc(sample(), linear: false)), isFalse);
    final grey = sample();
    for (final k in [1, 2]) {
      grey.p[k].setAll(0, grey.p[0]);
    }
    expect(looksBroadband(Doc(grey, linear: false)), isTrue);
  });

  test('easy mode finishes for linear and stretched photos', () async {
    for (final linear in [true, false]) {
      var d = Doc(sample(level: linear ? 0.05 : 1), linear: linear);
      d = await runAll(d, easyHead(d));
      d = await runAll(d, easyTail(easyDefaults()));
      expect(d.stars, isNull);
      expect(d.linear, isFalse);
    }
  });
}
