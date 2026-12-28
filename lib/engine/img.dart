import 'dart:math' as math;
import 'dart:typed_data';

/// Planar 32-bit float image, samples nominally in [0, 1].
/// This is the same working format PixInsight uses by default.
class Img {
  final int w, h;
  final List<Float32List> p;

  Img(this.w, this.h, this.p);
  Img.blank(this.w, this.h, int channels)
      : p = List.generate(channels, (_) => Float32List(w * h));

  int get n => w * h;
  int get c => p.length;
  bool get isColor => p.length >= 3;
  int get bytes => n * c * 4;

  Img copy() => Img(w, h, [for (final q in p) Float32List.fromList(q)]);

  /// Mono images become three identical planes, extra planes are dropped.
  Img toRgb() {
    if (c == 3) return this;
    if (c > 3) return Img(w, h, p.sublist(0, 3));
    return Img(w, h, [
      p[0],
      Float32List.fromList(p[0]),
      Float32List.fromList(p[0]),
    ]);
  }

  Float32List luminance() {
    if (c < 3) return Float32List.fromList(p[0]);
    final r = p[0], g = p[1], b = p[2];
    final out = Float32List(n);
    for (var i = 0; i < out.length; i++) {
      out[i] = 0.2126 * r[i] + 0.7152 * g[i] + 0.0722 * b[i];
    }
    return out;
  }

  /// Equal-weight intensity. Better than luminance for measuring linear data,
  /// where red (Ha) must not be undervalued.
  Float32List intensity() {
    if (c < 3) return Float32List.fromList(p[0]);
    final r = p[0], g = p[1], b = p[2];
    final out = Float32List(n);
    for (var i = 0; i < out.length; i++) {
      out[i] = (r[i] + g[i] + b[i]) / 3;
    }
    return out;
  }

  Img crop(int x, int y, int cw, int ch) {
    final out = Img.blank(cw, ch, c);
    for (var k = 0; k < c; k++) {
      for (var j = 0; j < ch; j++) {
        final s = (y + j) * w + x;
        out.p[k].setRange(j * cw, (j + 1) * cw, p[k], s);
      }
    }
    return out;
  }

  /// Integer area average, like IntegerResample.
  Img bin(int f) {
    if (f <= 1) return this;
    final nw = math.max(1, w ~/ f), nh = math.max(1, h ~/ f);
    final out = Img.blank(nw, nh, c);
    final fx = math.min(f, w), fy = math.min(f, h);
    for (var k = 0; k < c; k++) {
      final s = p[k], d = out.p[k];
      for (var y = 0; y < nh; y++) {
        for (var x = 0; x < nw; x++) {
          var sum = 0.0;
          for (var j = 0; j < fy; j++) {
            final o = (y * f + j) * w + x * f;
            for (var i = 0; i < fx; i++) {
              sum += s[o + i];
            }
          }
          d[y * nw + x] = sum / (fx * fy);
        }
      }
    }
    return out;
  }

  /// Quarter turns clockwise, then optional horizontal mirror.
  Img rotated(int turns, bool mirror) {
    turns %= 4;
    if (turns == 0 && !mirror) return this;
    final nw = turns.isOdd ? h : w, nh = turns.isOdd ? w : h;
    final out = Img.blank(nw, nh, c);
    for (var k = 0; k < c; k++) {
      final s = p[k], d = out.p[k];
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          int nx, ny;
          switch (turns) {
            case 1:
              nx = h - 1 - y;
              ny = x;
            case 2:
              nx = w - 1 - x;
              ny = h - 1 - y;
            case 3:
              nx = y;
              ny = w - 1 - x;
            default:
              nx = x;
              ny = y;
          }
          if (mirror) nx = nw - 1 - nx;
          d[ny * nw + nx] = s[y * w + x];
        }
      }
    }
    return out;
  }
}

double clamp01(double v) => v < 0 ? 0 : (v > 1 ? 1 : (v == v ? v : 0));

/// Median and normalised MAD (an outlier-proof sigma).
class Stats {
  final double median, sigma;
  const Stats(this.median, this.sigma);

  static Stats of(Float32List a, {int maxSamples = 200000}) {
    if (a.isEmpty) return const Stats(0, 0);
    // An odd step that is unlikely to line up with image columns.
    var step = math.max(1, a.length ~/ maxSamples);
    if (step > 1 && step.isEven) step++;
    final s = Float32List((a.length + step - 1) ~/ step);
    for (var i = 0, j = 0; j < s.length; i += step, j++) {
      s[j] = a[i];
    }
    s.sort();
    final m = s[s.length ~/ 2];
    for (var j = 0; j < s.length; j++) {
      s[j] = (s[j] - m).abs();
    }
    s.sort();
    return Stats(m, 1.4826 * s[s.length ~/ 2]);
  }
}

double medianOf(List<double> v) {
  if (v.isEmpty) return 0;
  final s = [...v]..sort();
  return s[s.length ~/ 2];
}

/// PixInsight's midtones transfer function.
double mtf(double m, double x) {
  if (x <= 0) return 0;
  if (x >= 1) return 1;
  if (m == 0.5) return x;
  return (m - 1) * x / ((2 * m - 1) * x - m);
}

/// Shadows clip and midtones balance for one channel.
class Stf {
  final double shadows, midtones;
  const Stf(this.shadows, this.midtones);

  double apply(double v) => mtf(midtones, (v - shadows) / (1 - shadows));

  /// Same recipe as ScreenTransferFunction's Auto Stretch button.
  static Stf auto(Stats s, {double clip = -2.8, double target = 0.25}) {
    final c0 = (s.median + clip * s.sigma).clamp(0.0, 0.99).toDouble();
    final x = (s.median - c0) / (1 - c0);
    if (x <= 0) return Stf(c0, 0.5);
    return Stf(c0, mtf(target, x).clamp(1e-6, 1 - 1e-6).toDouble());
  }

  static List<Stf> forImage(Img im,
      {bool linked = true, double clip = -2.8, double target = 0.25}) {
    final st = [for (final q in im.p) Stats.of(q)];
    if (!linked || im.c == 1) {
      return [for (final s in st) auto(s, clip: clip, target: target)];
    }
    var c0 = 0.0, med = 0.0;
    for (final s in st) {
      c0 += (s.median + clip * s.sigma) / im.c;
      med += s.median / im.c;
    }
    c0 = c0.clamp(0.0, 0.99).toDouble();
    final x = (med - c0) / (1 - c0);
    final m = x <= 0 ? 0.5 : mtf(target, x).clamp(1e-6, 1 - 1e-6).toDouble();
    return List.filled(im.c, Stf(c0, m));
  }
}

/// RGBA8888 pixels for the screen, optionally through a temporary stretch.
Uint8List toRgba(Img im, {List<Stf>? stf}) {
  final out = Uint8List(im.n * 4);
  for (var k = 0; k < 3; k++) {
    final ch = im.c >= 3 ? k : 0;
    final s = im.p[ch];
    final t = stf == null ? null : stf[ch];
    // 16-bit lookup: far quicker than the transfer function per pixel.
    final lut = Uint8List(65536);
    for (var i = 0; i < 65536; i++) {
      final v = i / 65535;
      lut[i] = (clamp01(t == null ? v : t.apply(v)) * 255 + 0.5).floor();
    }
    for (var i = 0, j = k; i < s.length; i++, j += 4) {
      out[j] = lut[(clamp01(s[i]) * 65535 + 0.5).floor()];
    }
  }
  for (var j = 3; j < out.length; j += 4) {
    out[j] = 255;
  }
  return out;
}

/// 256-bin histogram per channel of 8-bit RGBA data.
List<Int32List> histogram(Uint8List rgba) {
  final hs = List.generate(3, (_) => Int32List(256));
  for (var j = 0; j + 3 < rgba.length; j += 4) {
    hs[0][rgba[j]]++;
    hs[1][rgba[j + 1]]++;
    hs[2][rgba[j + 2]]++;
  }
  return hs;
}
