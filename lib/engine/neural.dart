import 'dart:math' as math;
import 'dart:typed_data';

import 'pool_web.dart' if (dart.library.io) 'pool_io.dart';

/// Weights of the two built-in networks, exactly as stored in the asset files.
class AiModels {
  final Uint8List stars, denoise;
  const AiModels(this.stars, this.denoise);
}

/// Feature maps, row by row with all channels of a pixel side by side.
class _Map {
  final int w, h, c;
  final Float32List d;
  _Map(this.w, this.h, this.c) : d = Float32List(w * h * c);
}

class _Layer {
  final int k, cin, cout;
  final Float32x4List w;
  final Float32x4List bias;
  _Layer(this.k, this.cin, this.cout, this.w, this.bias);
}

/// A small U-Net (about 380 000 weights) written in plain Dart. It uses the
/// processor's SIMD unit, so the app needs no native machine learning library.
class StarNet {
  final List<_Layer> _l;

  /// How much of a negative signal passes the activation; 0 is a plain ReLU.
  final double _slope;
  StarNet._(this._l, this._slope);

  int get inputs => _l.first.cin;

  /// File layout: "ANN1", layer count, activation slope, then per layer k, inputs, outputs as
  /// 16-bit integers followed by weights and biases as 16-bit floats.
  factory StarNet.parse(Uint8List b) {
    final d = ByteData.sublistView(b);
    if (d.getUint32(0) != 0x414E4E31) throw const FormatException('Bad model file');
    final slope = d.getUint16(6, Endian.little) / 1000;
    var p = 8;
    final layers = <_Layer>[];
    for (var i = d.getUint16(4, Endian.little); i > 0; i--) {
      final k = d.getUint16(p, Endian.little);
      final cin = d.getUint16(p + 2, Endian.little);
      final cout = d.getUint16(p + 4, Endian.little);
      p += 6;
      final blocks = cout ~/ 4, per = k * k * cin;
      final w = Float32List(cout * per);
      // Stored output-first; regrouped so four outputs are computed at once.
      for (var o = 0; o < cout; o++) {
        for (var c = 0; c < cin; c++) {
          for (var q = 0; q < k * k; q++, p += 2) {
            w[((o >> 2) * per + q * cin + c) * 4 + (o & 3)] =
                _half(d.getUint16(p, Endian.little));
          }
        }
      }
      final bias = Float32List(cout);
      for (var o = 0; o < cout; o++, p += 2) {
        bias[o] = _half(d.getUint16(p, Endian.little));
      }
      layers.add(_Layer(k, cin, cout, w.buffer.asFloat32x4List(),
          bias.buffer.asFloat32x4List(0, blocks)));
    }
    return StarNet._(layers, slope);
  }

  static double _half(int v) {
    final s = v >> 15 == 0 ? 1.0 : -1.0, e = v >> 10 & 31, m = v & 1023;
    if (e == 0) return s * m * 5.9604644775390625e-8;
    return s * (1 + m / 1024) * math.pow(2, e - 15);
  }

  _Map _conv(_Layer l, _Map x, {bool relu = false}) {
    final k = l.k, down = k == 2, cin = l.cin, pad = k == 3 ? 1 : 0;
    var src = x.d;
    var sw = x.w;
    if (pad == 1) {
      sw = x.w + 2;
      src = Float32List(sw * (x.h + 2) * cin);
      for (var y = 0; y < x.h; y++) {
        src.setRange(((y + 1) * sw + 1) * cin, ((y + 1) * sw + 1 + x.w) * cin,
            x.d, y * x.w * cin);
      }
    }
    final out = _Map(down ? x.w >> 1 : x.w, down ? x.h >> 1 : x.h, l.cout);
    final o4 = out.d.buffer.asFloat32x4List();
    final nb = l.cout >> 2, w = l.w, run = k * cin, step = down ? 2 : 1;
    final rowLen = sw * cin, per = k * run;
    // max(a, slope * a) equals a leaky ReLU, and a plain one for slope 0.
    final leak = Float32x4.splat(_slope);
    for (var y = 0; y < out.h; y++) {
      for (var x0 = 0; x0 < out.w; x0++) {
        final at = (y * step * sw + x0 * step) * cin;
        final oi = (y * out.w + x0) * nb;
        var b = 0;
        // Two groups of four outputs per pass keep the registers busy.
        for (; b + 1 < nb; b += 2) {
          var a0 = l.bias[b], a1 = l.bias[b + 1];
          var w0 = b * per, w1 = w0 + per;
          for (var r = 0; r < k; r++) {
            var i = at + r * rowLen;
            for (var t = 0; t < run; t++) {
              final v = Float32x4.splat(src[i++]);
              a0 += v * w[w0++];
              a1 += v * w[w1++];
            }
          }
          o4[oi + b] = relu ? a0.max(a0 * leak) : a0;
          o4[oi + b + 1] = relu ? a1.max(a1 * leak) : a1;
        }
        for (; b < nb; b++) {
          var a0 = l.bias[b];
          var w0 = b * per;
          for (var r = 0; r < k; r++) {
            var i = at + r * rowLen;
            for (var t = 0; t < run; t++) {
              a0 += Float32x4.splat(src[i++]) * w[w0++];
            }
          }
          o4[oi + b] = relu ? a0.max(a0 * leak) : a0;
        }
      }
    }
    return out;
  }

  static void _add(_Map a, _Map b) {
    for (var i = 0; i < a.d.length; i++) {
      a.d[i] += b.d[i];
    }
  }

  static _Map _double(_Map a) {
    final o = _Map(a.w * 2, a.h * 2, a.c);
    for (var y = 0; y < o.h; y++) {
      for (var x = 0; x < o.w; x++) {
        final s = ((y >> 1) * a.w + (x >> 1)) * a.c;
        o.d.setRange((y * o.w + x) * a.c, (y * o.w + x + 1) * a.c, a.d, s);
      }
    }
    return o;
  }

  /// Runs one square tile of three planes stored one after another. [n] must
  /// be a multiple of 16.
  Float32List tile(Float32List p, int n, double cond) {
    final l = _l, m = n >> 1, area = n * n;
    final x = _Map(m, m, inputs);
    for (var y = 0, o = 0; y < m; y++) {
      for (var xx = 0; xx < m; xx++) {
        for (var c = 0; c < 3; c++) {
          final i = c * area + y * 2 * n + xx * 2;
          x.d[o++] = p[i];
          x.d[o++] = p[i + 1];
          x.d[o++] = p[i + n];
          x.d[o++] = p[i + n + 1];
        }
        if (inputs == 13) x.d[o++] = cond;
      }
    }
    _Map r(int i, _Map v) => _conv(l[i], v, relu: true);
    _Map pair(int i, _Map v) {
      final q = r(i + 1, r(i, v));
      _add(q, v);
      return q;
    }

    final e0 = r(1, r(0, x));
    final e1 = pair(3, r(2, e0));
    final e2 = pair(6, r(5, e1));
    var t = pair(9, r(8, e2));
    _Map up(int i, _Map skip) {
      final q = _double(_conv(l[i], t));
      _add(q, skip);
      return q;
    }

    t = pair(12, up(11, e2));
    t = pair(15, up(14, e1));
    t = r(18, up(17, e0));
    t = _conv(l[19], t);
    final out = Float32List.fromList(p);
    for (var y = 0, o = 0; y < m; y++) {
      for (var xx = 0; xx < m; xx++) {
        for (var c = 0; c < 3; c++, o += 4) {
          final i = c * area + y * 2 * n + xx * 2;
          out[i] += t.d[o];
          out[i + 1] += t.d[o + 1];
          out[i + n] += t.d[o + 2];
          out[i + n + 1] += t.d[o + 3];
        }
      }
    }
    return out;
  }
}

typedef TileJob = (Uint8List model, List<Float32List> tiles, double cond);

const _tile = 320, _margin = 32;

/// Runs every tile of a job. Top-level so it can be sent to another isolate.
List<Float32List> runTiles(TileJob j) {
  final net = StarNet.parse(j.$1);
  return [for (final t in j.$2) net.tile(t, _tile, j.$3)];
}

/// Applies a network to three planes, using all processor cores.
Future<List<Float32List>> applyNetwork(
    Uint8List model, List<Float32List> planes, int w, int h,
    {double cond = 0}) async {
  const core = _tile - 2 * _margin;
  int mirror(int i, int n) {
    if (n == 1) return 0;
    final per = 2 * (n - 1);
    i = i.abs() % per;
    return i >= n ? per - i : i;
  }

  final pos = [
    for (var y = 0; y < h; y += core)
      for (var x = 0; x < w; x += core) (x, y)
  ];
  Float32List cut(int x0, int y0) {
    final t = Float32List(3 * _tile * _tile);
    var o = 0;
    for (final p in planes) {
      for (var y = 0; y < _tile; y++) {
        final row = mirror(y0 - _margin + y, h) * w;
        for (var x = 0; x < _tile; x++) {
          t[o++] = p[row + mirror(x0 - _margin + x, w)];
        }
      }
    }
    return t;
  }

  final out = [for (final _ in planes) Float32List(w * h)];
  final workers = math.min(cores, pos.length);
  // A few tiles at a time per worker, so memory stays low on phones.
  const batch = 4;
  var next = 0;
  Future<void> work() async {
    while (next < pos.length) {
      final from = next, to = math.min(pos.length, from + batch);
      next = to;
      final part = pos.sublist(from, to);
      final res = await inBackground(
          runTiles, (model, [for (final (x, y) in part) cut(x, y)], cond));
      for (var i = 0; i < part.length; i++) {
        final (x0, y0) = part[i];
        final cw = math.min(core, w - x0), ch = math.min(core, h - y0);
        for (var c = 0; c < 3; c++) {
          for (var y = 0; y < ch; y++) {
            final s = c * _tile * _tile + (y + _margin) * _tile + _margin;
            out[c].setRange(
                (y0 + y) * w + x0, (y0 + y) * w + x0 + cw, res[i], s);
          }
        }
      }
    }
  }

  await Future.wait([for (var i = 0; i < workers; i++) work()]);
  return out;
}
