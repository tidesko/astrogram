import 'dart:math' as math;
import 'dart:typed_data';

import 'img.dart';

/// Separable convolution with mirrored edges.
Float32List convolve(Float32List a, int w, int h, List<double> kernel,
    {int step = 1}) {
  final r = kernel.length ~/ 2;
  final k = Float64List.fromList(kernel);
  final tmp = Float32List(a.length), out = Float32List(a.length);
  int mir(int i, int n) {
    if (n == 1) return 0;
    final per = 2 * (n - 1);
    i = i.abs() % per;
    return i >= n ? per - i : i;
  }

  final reach = r * step;
  for (var y = 0; y < h; y++) {
    final o = y * w;
    for (var x = 0; x < w; x++) {
      var s = 0.0;
      if (x >= reach && x < w - reach) {
        for (var i = 0, q = o + x - reach; i < k.length; i++, q += step) {
          s += k[i] * a[q];
        }
      } else {
        for (var i = 0; i < k.length; i++) {
          s += k[i] * a[o + mir(x + (i - r) * step, w)];
        }
      }
      tmp[o + x] = s;
    }
  }
  final rows = Int32List(k.length);
  for (var y = 0; y < h; y++) {
    for (var i = 0; i < k.length; i++) {
      rows[i] = mir(y + (i - r) * step, h) * w;
    }
    final o = y * w;
    for (var x = 0; x < w; x++) {
      var s = 0.0;
      for (var i = 0; i < k.length; i++) {
        s += k[i] * tmp[rows[i] + x];
      }
      out[o + x] = s;
    }
  }
  return out;
}

List<double> gaussianKernel(double sigma) {
  final s = math.max(sigma, 0.05);
  final r = math.max(1, (s * 3).ceil());
  final k = [for (var i = -r; i <= r; i++) math.exp(-i * i / (2 * s * s))];
  final sum = k.reduce((a, b) => a + b);
  return [for (final v in k) v / sum];
}

/// Gaussian blur. Large radii use three box passes, so cost stays flat.
Float32List blur(Float32List a, int w, int h, double sigma) {
  if (sigma < 0.2) return Float32List.fromList(a);
  if (sigma < 4) return convolve(a, w, h, gaussianKernel(sigma));
  final r = math.max(1, ((math.sqrt(4 * sigma * sigma + 1) - 1) / 2).round());
  var cur = a;
  for (var i = 0; i < 3; i++) {
    cur = _box(cur, w, h, r);
  }
  return cur;
}

Float32List _box(Float32List a, int w, int h, int r) {
  final t = Float32List(a.length), out = Float32List(a.length);
  final norm = 1 / (2 * r + 1);
  for (var y = 0; y < h; y++) {
    final o = y * w;
    var s = 0.0;
    for (var i = -r; i <= r; i++) {
      s += a[o + i.clamp(0, w - 1)];
    }
    for (var x = 0; x < w; x++) {
      t[o + x] = s * norm;
      s += a[o + math.min(w - 1, x + r + 1)] - a[o + math.max(0, x - r)];
    }
  }
  final acc = Float64List(w);
  for (var i = -r; i <= r; i++) {
    final o = i.clamp(0, h - 1) * w;
    for (var x = 0; x < w; x++) {
      acc[x] += t[o + x];
    }
  }
  for (var y = 0; y < h; y++) {
    final o = y * w;
    final add = math.min(h - 1, y + r + 1) * w, sub = math.max(0, y - r) * w;
    for (var x = 0; x < w; x++) {
      out[o + x] = acc[x] * norm;
      acc[x] += t[add + x] - t[sub + x];
    }
  }
  return out;
}

/// Running minimum or maximum over a square window (van Herk / monotonic
/// queue), independent of radius.
Float32List extremum(Float32List a, int w, int h, int r, {required bool max}) {
  if (r < 1) return Float32List.fromList(a);
  final sign = max ? 1.0 : -1.0;
  void line(Float32List src, int so, int ss, Float32List dst, int n, Int32List q,
      Float64List v) {
    for (var i = 0; i < n; i++) {
      v[i] = src[so + i * ss] * sign;
    }
    var head = 0, tail = 0;
    for (var i = 0; i < n + r; i++) {
      if (i < n) {
        while (tail > head && v[q[tail - 1]] <= v[i]) {
          tail--;
        }
        q[tail++] = i;
      }
      final c = i - r;
      if (c >= 0) {
        while (q[head] < c - r) {
          head++;
        }
        dst[so + c * ss] = v[q[head]] * sign;
      }
    }
  }

  final n = math.max(w, h);
  final q = Int32List(n + 1);
  final v = Float64List(n);
  final t = Float32List(a.length), out = Float32List(a.length);
  for (var y = 0; y < h; y++) {
    line(a, y * w, 1, t, w, q, v);
  }
  for (var x = 0; x < w; x++) {
    line(t, x, w, out, h, q, v);
  }
  return out;
}

const _b3 = [1 / 16, 4 / 16, 6 / 16, 4 / 16, 1 / 16];

/// Starlet (à trous B3 spline) smoothing step for layer [j].
Float32List starletSmooth(Float32List a, int w, int h, int j) =>
    convolve(a, w, h, _b3, step: 1 << j);

/// Wavelet noise reduction as in MultiscaleLinearTransform: each layer is
/// soft-thresholded at a multiple of its own measured noise.
Float32List starletDenoise(
    Float32List a, int w, int h, int layers, double k, double detail) {
  var cur = a;
  final sum = Float32List(a.length);
  for (var j = 0; j < layers; j++) {
    if ((2 << j) * 2 >= math.min(w, h)) break;
    final sm = starletSmooth(cur, w, h, j);
    final d = Float32List(a.length);
    for (var i = 0; i < d.length; i++) {
      d[i] = cur[i] - sm[i];
    }
    // Coarser layers hold more real structure, so ease off there.
    // The finest layers are nearly all noise and need a firmer hand, or lone
    // outliers survive as specks.
    final firm = j == 0 ? 1.7 : (j == 1 ? 1.4 : 1.0);
    final t = k * firm * Stats.of(d).sigma * math.pow(1 - 0.6 * detail, j);
    for (var i = 0; i < d.length; i++) {
      final v = d[i], m = v.abs();
      // Garrote shrinkage: removes noise, leaves strong detail unbiased.
      if (m > t) sum[i] += v - t * t / v;
    }
    cur = sm;
  }
  for (var i = 0; i < sum.length; i++) {
    sum[i] += cur[i];
  }
  return sum;
}

class Star {
  final double x, y, peak, fwhm;
  const Star(this.x, this.y, this.peak, this.fwhm);
}

/// Finds isolated, unsaturated stars and measures their half-flux width.
List<Star> detectStars(Float32List lum, int w, int h, {int max = 400}) {
  final bg = blur(lum, w, h, 12);
  final d = Float32List(lum.length);
  for (var i = 0; i < d.length; i++) {
    d[i] = lum[i] - bg[i];
  }
  final sm = blur(d, w, h, 0.8);
  final st = Stats.of(sm);
  final thr = st.median + 8 * st.sigma;
  const r = 6;
  final peaks = <int>[];
  for (var y = r + 2; y < h - r - 2; y++) {
    for (var x = r + 2; x < w - r - 2; x++) {
      final i = y * w + x, v = sm[i];
      if (v <= thr || v <= 0) continue;
      if (v < sm[i - 1] ||
          v <= sm[i + 1] ||
          v < sm[i - w] ||
          v <= sm[i + w] ||
          v < sm[i - w - 1] ||
          v <= sm[i + w + 1] ||
          v < sm[i - w + 1] ||
          v <= sm[i + w - 1]) {
        continue;
      }
      if (lum[i] > 0.95) continue;
      peaks.add(i);
    }
  }
  peaks.sort((a, b) => sm[b].compareTo(sm[a]));
  final out = <Star>[];
  for (final i in peaks) {
    if (out.length >= max) break;
    final x = i % w, y = i ~/ w;
    // Local background: median of a ring.
    final ring = <double>[];
    for (var t = 0; t < 24; t++) {
      final ang = t * math.pi / 12;
      ring.add(lum[(y + (r + 1) * math.sin(ang)).round() * w +
          (x + (r + 1) * math.cos(ang)).round()]);
    }
    final b = medianOf(ring);
    final pk = lum[i] - b;
    if (pk <= 4 * st.sigma) continue;
    var area = 0.0;
    for (var yy = -r; yy <= r; yy++) {
      for (var xx = -r; xx <= r; xx++) {
        // Fractional coverage gives sub-pixel precision.
        final v = (lum[i + yy * w + xx] - b) / pk;
        area += ((v - 0.5) * 4 + 0.5).clamp(0.0, 1.0);
      }
    }
    final f = 2 * math.sqrt(area / math.pi);
    if (f < 1.05 || f > 9) continue; // hot pixel or nebula knot
    out.add(Star(x.toDouble(), y.toDouble(), pk, f));
  }
  return out;
}

double? measureFwhm(Float32List lum, int w, int h) {
  final s = detectStars(lum, w, h);
  if (s.length < 5) return null;
  return medianOf([for (final v in s) v.fwhm]);
}

/// Fills masked pixels from their surroundings with a push-pull pyramid.
Float32List inpaint(Float32List a, Uint8List mask, int w, int h) {
  final val = <Float32List>[], wt = <Float32List>[];
  final ws = <int>[w], hs = <int>[h];
  final v0 = Float32List(a.length), w0 = Float32List(a.length);
  for (var i = 0; i < a.length; i++) {
    if (mask[i] == 0) {
      v0[i] = a[i];
      w0[i] = 1;
    }
  }
  val.add(v0);
  wt.add(w0);
  while (ws.last > 2 || hs.last > 2) {
    final pw = ws.last, ph = hs.last, pv = val.last, pq = wt.last;
    final nw = (pw + 1) ~/ 2, nh = (ph + 1) ~/ 2;
    final nv = Float32List(nw * nh), nq = Float32List(nw * nh);
    for (var y = 0; y < nh; y++) {
      for (var x = 0; x < nw; x++) {
        var s = 0.0, q = 0.0;
        for (var j = 0; j < 2; j++) {
          for (var i = 0; i < 2; i++) {
            final xx = 2 * x + i, yy = 2 * y + j;
            if (xx >= pw || yy >= ph) continue;
            final o = yy * pw + xx;
            s += pv[o] * pq[o];
            q += pq[o];
          }
        }
        if (q > 0) {
          nv[y * nw + x] = s / q;
          nq[y * nw + x] = math.min(1, q);
        }
      }
    }
    val.add(nv);
    wt.add(nq);
    ws.add(nw);
    hs.add(nh);
  }
  for (var l = val.length - 2; l >= 0; l--) {
    final cw = ws[l], ch = hs[l], cv = val[l], cq = wt[l];
    final up = resizeBilinear(val[l + 1], ws[l + 1], hs[l + 1], cw, ch);
    for (var i = 0; i < cv.length; i++) {
      final q = cq[i];
      if (q < 1) cv[i] = cv[i] * q + up[i] * (1 - q);
    }
  }
  // Smooth only the repaired area to hide pyramid blocks.
  final sm = blur(val[0], w, h, 1.5);
  final out = Float32List.fromList(a);
  for (var i = 0; i < out.length; i++) {
    if (mask[i] != 0) out[i] = sm[i];
  }
  return out;
}

Float32List resizeBilinear(Float32List a, int w, int h, int nw, int nh) {
  final out = Float32List(nw * nh);
  final sx = w / nw, sy = h / nh;
  final x0 = Int32List(nw), x1 = Int32List(nw);
  final fx = Float32List(nw);
  for (var x = 0; x < nw; x++) {
    final u = ((x + 0.5) * sx - 0.5).clamp(0.0, w - 1.0);
    x0[x] = u.floor();
    x1[x] = math.min(w - 1, x0[x] + 1);
    fx[x] = u - x0[x];
  }
  for (var y = 0; y < nh; y++) {
    final v = ((y + 0.5) * sy - 0.5).clamp(0.0, h - 1.0);
    final ya = v.floor(), yb = math.min(h - 1, ya + 1);
    final fy = v - ya;
    for (var x = 0; x < nw; x++) {
      final f = fx[x];
      final t = a[ya * w + x0[x]] * (1 - f) + a[ya * w + x1[x]] * f;
      final b = a[yb * w + x0[x]] * (1 - f) + a[yb * w + x1[x]] * f;
      out[y * nw + x] = t * (1 - fy) + b * fy;
    }
  }
  return out;
}

/// Solves a dense linear system with partial pivoting.
Float64List solve(List<Float64List> m, Float64List b) {
  final n = b.length;
  for (var c = 0; c < n; c++) {
    var p = c;
    for (var r = c + 1; r < n; r++) {
      if (m[r][c].abs() > m[p][c].abs()) p = r;
    }
    if (m[p][c].abs() < 1e-14) continue;
    final t = m[p];
    m[p] = m[c];
    m[c] = t;
    final tb = b[p];
    b[p] = b[c];
    b[c] = tb;
    for (var r = c + 1; r < n; r++) {
      final f = m[r][c] / m[c][c];
      if (f == 0) continue;
      for (var k = c; k < n; k++) {
        m[r][k] -= f * m[c][k];
      }
      b[r] -= f * b[c];
    }
  }
  final x = Float64List(n);
  for (var r = n - 1; r >= 0; r--) {
    var s = b[r];
    for (var k = r + 1; k < n; k++) {
      s -= m[r][k] * x[k];
    }
    x[r] = m[r][r].abs() < 1e-14 ? 0 : s / m[r][r];
  }
  return x;
}

/// Noise sigma as a function of brightness. Stretched and photon-limited data
/// are noisier in some tones than in others.
class NoiseCurve {
  final List<double> level, sigma;
  NoiseCurve(this.level, this.sigma);

  factory NoiseCurve.of(Float32List a, int w, int h) {
    final s0 = starletSmooth(a, w, h, 0), s1 = starletSmooth(s0, w, h, 1);
    // JPEG and debayered noise is blotchy, so coarser layers count too.
    final s2 = starletSmooth(s1, w, h, 2);
    final step = math.max(1, a.length ~/ 160000) | 1;
    final idx = [for (var i = 0; i < a.length; i += step) i]
      ..sort((x, y) => s1[x].compareTo(s1[y]));
    const bins = 12;
    final lv = <double>[], sg = <double>[];
    for (var b = 0; b < bins; b++) {
      final part = idx.sublist(b * idx.length ~/ bins, (b + 1) * idx.length ~/ bins);
      if (part.length < 20) continue;
      // The 35th percentile of the residual ignores real structure.
      double spread(double Function(int) f) {
        final v = [for (final i in part) f(i).abs()]..sort();
        return v[(v.length * 0.35).floor()] / 0.4538;
      }

      final d0 = spread((i) => a[i] - s0[i]), d1 = spread((i) => s0[i] - s1[i]);
      lv.add(s1[part[part.length ~/ 2]]);
      final d2 = spread((i) => s1[i] - s2[i]);
      sg.add(math.sqrt(d0 * d0 + d1 * d1 + d2 * d2));
    }
    final floor = medianOf(sg) * 0.25;
    final cap = sg.isEmpty ? 0.0 : 2.5 * medianOf(sg);
    return NoiseCurve(lv, [for (final x in sg) x.clamp(floor, cap).toDouble()]);
  }

  double at(double v) {
    if (level.isEmpty) return 0;
    if (v <= level.first) return sigma.first;
    for (var i = 1; i < level.length; i++) {
      if (v < level[i]) {
        final d = level[i] - level[i - 1];
        final t = d > 0 ? (v - level[i - 1]) / d : 0.0;
        return sigma[i - 1] + (sigma[i] - sigma[i - 1]) * t;
      }
    }
    return sigma.last;
  }
}

/// Non-local means: averages pixels whose surroundings look alike, so edges and
/// filaments stay sharp while noise cancels. Similarity is judged on [guide]
/// and applied to every plane. Works in tiles that fit the processor cache.
List<Float32List> nonLocalMeans(Float32List guide, List<Float32List> planes,
    int w, int h, double strength, {int search = 4}) {
  final curve = NoiseCurve.of(guide, w, h);
  final look = blur(guide, w, h, 1.5);
  final inv = Float32List(guide.length);
  // The curve is smooth, so a table is as good as evaluating it per pixel.
  final table = Float32List(1025);
  for (var i = 0; i < 1025; i++) {
    final s = math.max(1e-6, curve.at(i * i / (1024 * 1024)));
    table[i] = 1 / (s * s);
  }
  for (var i = 0; i < inv.length; i++) {
    inv[i] = table[(math.sqrt(clamp01(look[i])) * 1024).toInt()];
  }
  final out = [for (final _ in planes) Float32List(guide.length)];
  final pad = search + 2;
  const size = 160;
  for (var ty = 0; ty < h; ty += size) {
    for (var tx = 0; tx < w; tx += size) {
      final x0 = math.max(0, tx - pad), y0 = math.max(0, ty - pad);
      final x1 = math.min(w, tx + size + pad), y1 = math.min(h, ty + size + pad);
      final tw = x1 - x0, th = y1 - y0;
      Float32List cut(Float32List a) {
        final t = Float32List(tw * th);
        for (var y = 0; y < th; y++) {
          t.setRange(y * tw, (y + 1) * tw, a, (y0 + y) * w + x0);
        }
        return t;
      }

      final res = _nlmTile(cut(guide), cut(inv), [for (final p in planes) cut(p)],
          tw, th, 1 / (strength * strength), search);
      final ex = math.min(w, tx + size), ey = math.min(h, ty + size);
      for (var c = 0; c < planes.length; c++) {
        for (var y = ty; y < ey; y++) {
          out[c].setRange(
              y * w + tx, y * w + ex, res[c], (y - y0) * tw + tx - x0);
        }
      }
    }
  }
  return out;
}

final Float32List _expTable =
    Float32List.fromList([for (var i = 0; i < 1025; i++) math.exp(-i / 128)]);

List<Float32List> _nlmTile(Float32List g, Float32List inv, List<Float32List> pl,
    int w, int h, double k, int search) {
  final n = w * h, lut = _expTable;
  final mono = pl.length < 3;
  final a = pl[0], b = mono ? a : pl[1], c = mono ? a : pl[2];
  final sa = Float32List.fromList(a);
  final sb = mono ? sa : Float32List.fromList(b);
  final sc = mono ? sa : Float32List.fromList(c);
  final wt = Float32List(n)..fillRange(0, n, 1);
  final d2 = Float32List(n), tmp = Float32List(n);
  final col = Float32List(w);
  for (var dy = 0; dy <= search; dy++) {
    for (var dx = -search; dx <= search; dx++) {
      if (dy == 0 && dx <= 0) continue;
      if (dx * dx + dy * dy > search * search + 1) continue;
      final off = dy * w + dx;
      final x0 = math.max(0, -dx), x1 = math.min(w, w - dx), hh = h - dy;
      d2.fillRange(0, n, 0);
      for (var y = 0; y < hh; y++) {
        for (var i = y * w + x0, e = y * w + x1; i < e; i++) {
          final d = g[i] - g[i + off];
          d2[i] = d * d * inv[i];
        }
      }
      // 5 x 5 box sum: rows first, then a running column sum.
      for (var y = 0; y < hh; y++) {
        final o = y * w;
        var s = d2[o] + d2[o + 1];
        for (var x = 0; x < w; x++) {
          if (x + 2 < w) s += d2[o + x + 2];
          if (x > 2) s -= d2[o + x - 3];
          tmp[o + x] = s;
        }
      }
      col.fillRange(0, w, 0);
      for (var y = 0; y < 2 && y < hh; y++) {
        for (var x = 0; x < w; x++) {
          col[x] += tmp[y * w + x];
        }
      }
      for (var y = 0; y < hh; y++) {
        final o = y * w;
        final add = y + 2 < hh, sub = y > 2;
        for (var x = 0; x < w; x++) {
          var v = col[x];
          if (add) v += tmp[o + 2 * w + x];
          if (sub) v -= tmp[o - 3 * w + x];
          col[x] = v;
          if (x < x0 || x >= x1) continue;
          final q = (v * 0.04 - 2) * k; // 2 is what pure noise gives
          if (q >= 8) continue;
          final f = q <= 0 ? 1.0 : lut[(q * 128).toInt()];
          final i = o + x, j = i + off;
          wt[i] += f;
          wt[j] += f;
          sa[i] += f * a[j];
          sa[j] += f * a[i];
          if (mono) continue;
          sb[i] += f * b[j];
          sb[j] += f * b[i];
          sc[i] += f * c[j];
          sc[j] += f * c[i];
        }
      }
    }
  }
  for (var i = 0; i < n; i++) {
    final q = 1 / wt[i];
    sa[i] *= q;
    if (mono) continue;
    sb[i] *= q;
    sc[i] *= q;
  }
  return mono ? [sa] : [sa, sb, sc];
}

/// Fills tiny dark pits that noise leaves behind. Pits much deeper than the
/// noise are real (dust, dark globules) and stay.
void fillPits(Float32List a, Float32List noisy, int w, int h) {
  final curve = NoiseCurve.of(noisy, w, h);
  final top = extremum(a, w, h, 3, max: true);
  final close = extremum(top, w, h, 3, max: false);
  final base = blur(a, w, h, 4);
  for (var i = 0; i < a.length; i++) {
    final s = curve.at(base[i]);
    final deep = close[i] - a[i];
    if (deep <= 0 || s <= 0) continue;
    // Fades out near real edges, so the repair never leaves a seam.
    final edge = (top[i] - close[i]) / s;
    final f = (1 - (deep / s - 2.5) / 2.5).clamp(0.0, 1.0) *
        (1 - (edge - 1) / 2).clamp(0.0, 1.0);
    final to = math.min(close[i], base[i]);
    if (to > a[i]) a[i] += f * (to - a[i]);
  }
}

/// Edge-preserving smoothing (self-guided filter). Used as the base for local
/// contrast, so bright edges do not grow halos.
Float32List guidedSmooth(Float32List a, int w, int h, int r, double eps) {
  final n = a.length;
  final sq = Float32List(n);
  for (var i = 0; i < n; i++) {
    sq[i] = a[i] * a[i];
  }
  final m = _box(a, w, h, r), v = _box(sq, w, h, r);
  final ka = Float32List(n), kb = Float32List(n);
  for (var i = 0; i < n; i++) {
    final s = math.max(0.0, v[i] - m[i] * m[i]);
    ka[i] = s / (s + eps * eps);
    kb[i] = m[i] * (1 - ka[i]);
  }
  final ma = _box(ka, w, h, r), mb = _box(kb, w, h, r);
  final out = Float32List(n);
  for (var i = 0; i < n; i++) {
    out[i] = ma[i] * a[i] + mb[i];
  }
  return out;
}
