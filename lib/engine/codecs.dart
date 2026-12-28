import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'img.dart';
import 'zlib_web.dart' if (dart.library.io) 'zlib_io.dart';

class CodecError implements Exception {
  final String message;
  CodecError(this.message);
  @override
  String toString() => message;
}

/// Decodes FITS, XISF, TIFF and PNG at full bit depth. Returns null for other
/// formats (JPEG, WebP...), which the user interface decodes itself.
Img? decodeAstro(Uint8List b) {
  bool magic(String s, [int at = 0]) {
    if (b.length < at + s.length) return false;
    for (var i = 0; i < s.length; i++) {
      if (b[at + i] != s.codeUnitAt(i)) return false;
    }
    return true;
  }

  if (magic('SIMPLE')) return decodeFits(b);
  if (magic('XISF0100')) return decodeXisf(b);
  if (magic('II*\x00') || magic('MM\x00*')) return decodeTiff(b);
  if (magic('PNG', 1)) return decodePng(b);
  return null;
}

/// Brings float data into [0, 1] by guessing its original range.
void _normaliseFloat(Img im) {
  var mx = 0.0;
  for (final q in im.p) {
    for (var i = 0; i < q.length; i++) {
      final v = q[i];
      if (v.isNaN || v < 0) {
        q[i] = 0;
      } else if (v.isFinite && v > mx) {
        mx = v;
      }
    }
  }
  // Values just above 1 are resampling overshoot, not another scale.
  final d = mx <= 1.5 ? 1.0 : (mx <= 65535 * 1.02 && mx > 255 ? 65535.0 : mx);
  for (final q in im.p) {
    for (var i = 0; i < q.length; i++) {
      q[i] = clamp01(q[i] / d);
    }
  }
}

// ------------------------------------------------------------------ FITS

Img decodeFits(Uint8List b) {
  final bd = ByteData.sublistView(b);
  var pos = 0;
  while (pos + 2880 <= b.length) {
    final h = <String, String>{};
    var end = false;
    while (!end) {
      if (pos + 2880 > b.length) throw CodecError('The FITS header is cut short.');
      for (var i = 0; i < 36; i++) {
        final card = latin1.decode(Uint8List.sublistView(b, pos + i * 80, pos + i * 80 + 80));
        final key = card.substring(0, 8).trim();
        if (key == 'END') {
          end = true;
          break;
        }
        if (card.substring(8, 10) != '= ') continue;
        var v = card.substring(10).trim();
        if (v.startsWith("'")) {
          final e = v.indexOf("'", 1);
          v = v.substring(1, e < 0 ? v.length : e).trim();
        } else {
          v = v.split('/').first.trim();
        }
        h[key] = v;
      }
      pos += 2880;
    }
    int n(String k, [int d = 0]) => int.tryParse(h[k] ?? '') ?? d;
    double f(String k, double d) =>
        double.tryParse((h[k] ?? '').replaceAll('D', 'E')) ?? d;
    final bits = n('BITPIX'), axes = n('NAXIS');
    var count = axes == 0 ? 0 : 1;
    for (var i = 1; i <= axes; i++) {
      count *= n('NAXIS$i', 1);
    }
    if (h['ZIMAGE'] == 'T') {
      throw CodecError('This FITS file is tile-compressed (.fz). Unpack it first.');
    }
    final isImage = axes >= 2 && (h['XTENSION'] ?? 'IMAGE') == 'IMAGE';
    final bytes = (count + n('PCOUNT')) * bits.abs() ~/ 8;
    if (!isImage || count == 0) {
      pos += (bytes + 2879) ~/ 2880 * 2880; // table or empty unit: skip it
      continue;
    }
    final w = n('NAXIS1'), hh = n('NAXIS2');
    final planes = math.min(3, math.max(1, axes > 2 ? n('NAXIS3', 1) : 1));
    if (pos + w * hh * planes * (bits.abs() ~/ 8) > b.length) {
      throw CodecError('The FITS file is incomplete.');
    }
    final zero = f('BZERO', 0), scale = f('BSCALE', 1);
    var im = Img.blank(w, hh, planes);
    final size = bits.abs() ~/ 8;
    for (var k = 0; k < planes; k++) {
      final o = im.p[k];
      for (var i = 0, q = pos + k * w * hh * size; i < o.length; i++, q += size) {
        final double v = switch (bits) {
          8 => b[q].toDouble(),
          16 => bd.getInt16(q).toDouble(),
          32 => bd.getInt32(q).toDouble(),
          -32 => bd.getFloat32(q),
          -64 => bd.getFloat64(q),
          _ => throw CodecError('FITS with BITPIX $bits is not supported.'),
        };
        o[i] = v * scale + zero;
      }
    }
    if (bits > 0) {
      final d = bits == 8 ? 255.0 : (bits == 16 ? 65535.0 : 4294967295.0);
      for (final q in im.p) {
        for (var i = 0; i < q.length; i++) {
          q[i] = clamp01(q[i] / d);
        }
      }
    } else {
      _normaliseFloat(im);
    }
    final pattern = (h['BAYERPAT'] ?? '').toUpperCase();
    if (planes == 1 && RegExp(r'^(RGGB|BGGR|GRBG|GBRG)$').hasMatch(pattern)) {
      im = debayer(im, pattern);
    }
    if ((h['ROWORDER'] ?? '').toUpperCase() == 'BOTTOM-UP') {
      im = im.rotated(2, true);
    }
    return im;
  }
  throw CodecError('No image was found in this FITS file.');
}

/// Bilinear demosaicing for single unstacked frames.
Img debayer(Img m, String pattern) {
  final w = m.w, h = m.h, s = m.p[0];
  final out = Img.blank(w, h, 3);
  final col = [for (final c in pattern.split('')) 'RGB'.indexOf(c)];
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final sum = [0.0, 0.0, 0.0], cnt = [0, 0, 0];
      final own = col[(y & 1) * 2 + (x & 1)];
      for (var j = -1; j <= 1; j++) {
        for (var i = -1; i <= 1; i++) {
          final yy = y + j, xx = x + i;
          if (yy < 0 || xx < 0 || yy >= h || xx >= w) continue;
          final c = col[(yy & 1) * 2 + (xx & 1)];
          if (c == own && (i != 0 || j != 0)) continue;
          sum[c] += s[yy * w + xx];
          cnt[c]++;
        }
      }
      for (var c = 0; c < 3; c++) {
        out.p[c][y * w + x] = cnt[c] == 0 ? 0 : sum[c] / cnt[c];
      }
    }
  }
  return out;
}

Uint8List encodeFits(Img im, {List<String> history = const []}) {
  String card(String k, String v) => '${k.padRight(8)}= ${v.padLeft(20)}'.padRight(80);
  final cards = [
    card('SIMPLE', 'T'),
    card('BITPIX', '-32'),
    card('NAXIS', im.c > 1 ? '3' : '2'),
    card('NAXIS1', '${im.w}'),
    card('NAXIS2', '${im.h}'),
    if (im.c > 1) card('NAXIS3', '${im.c}'),
    "ROWORDER= 'TOP-DOWN'".padRight(80),
    for (final h in history)
      for (var i = 0; i < h.length; i += 70)
        'HISTORY  ${_ascii(h.substring(i, math.min(h.length, i + 70)))}'.padRight(80),
    'END'.padRight(80),
  ];
  final head = cards.join();
  final hn = (head.length + 2879) ~/ 2880 * 2880;
  final dn = (im.n * im.c * 4 + 2879) ~/ 2880 * 2880;
  final out = Uint8List(hn + dn)
    ..fillRange(0, hn, 32)
    ..setAll(0, ascii.encode(head));
  final bd = ByteData.sublistView(out);
  var q = hn;
  for (final p in im.p) {
    for (var i = 0; i < p.length; i++, q += 4) {
      bd.setFloat32(q, p[i]);
    }
  }
  return out;
}

String _ascii(String s) => s.replaceAll(RegExp(r'[^\x20-\x7e]'), '?');

// ------------------------------------------------------------------ XISF

/// PixInsight's native format, monolithic files.
Img decodeXisf(Uint8List b) {
  final bd = ByteData.sublistView(b);
  final xmlLen = bd.getUint32(8, Endian.little);
  final xml = utf8.decode(Uint8List.sublistView(b, 16, 16 + xmlLen), allowMalformed: true);
  final tag = RegExp(r'<Image\s([^>]*)>').firstMatch(xml)?.group(1);
  if (tag == null) throw CodecError('No image was found in this XISF file.');
  String? at(String k) => RegExp('(?:^|\\s)$k="([^"]*)"').firstMatch(tag)?.group(1);
  final geo = (at('geometry') ?? '').split(':').map(int.tryParse).toList();
  final loc = (at('location') ?? '').split(':');
  if (geo.length < 2 || geo.contains(null) || loc.first != 'attachment') {
    throw CodecError('This XISF layout is not supported. Save it as FITS instead.');
  }
  final w = geo[0]!, h = geo[1]!, c = geo.length > 2 ? geo[2]! : 1;
  final off = int.parse(loc[1]), size = int.parse(loc[2]);
  var data = Uint8List.sublistView(b, off, off + size);
  final fmt = at('sampleFormat') ?? 'Float32';
  final comp = at('compression');
  if (comp != null) {
    final part = comp.split(':');
    if (!part[0].startsWith('zlib')) {
      throw CodecError('XISF compression "${part[0]}" is not supported. '
          'Save it uncompressed or with zlib.');
    }
    final blocks = at('subblocks');
    if (blocks != null && blocks.isNotEmpty) {
      final bb = BytesBuilder(copy: false);
      var q = 0;
      for (final s in blocks.split(':')) {
        final n = int.parse(s.split(',').first);
        bb.add(zlibDecode(Uint8List.sublistView(data, q, q + n)));
        q += n;
      }
      data = bb.takeBytes();
    } else {
      data = zlibDecode(data);
    }
    if (part[0].endsWith('+sh')) {
      final item = int.parse(part[2]), n = data.length ~/ item;
      final u = Uint8List(data.length);
      for (var i = 0; i < n; i++) {
        for (var j = 0; j < item; j++) {
          u[i * item + j] = data[j * n + i];
        }
      }
      data = u;
    }
  }
  final e = at('byteOrder') == 'big' ? Endian.big : Endian.little;
  final d = ByteData.sublistView(data);
  final (int sz, double Function(int) rd) = switch (fmt) {
    'UInt8' => (1, (int q) => d.getUint8(q) / 255),
    'UInt16' => (2, (int q) => d.getUint16(q, e) / 65535),
    'UInt32' => (4, (int q) => d.getUint32(q, e) / 4294967295),
    'Float32' => (4, (int q) => d.getFloat32(q, e)),
    'Float64' => (8, (int q) => d.getFloat64(q, e)),
    _ => throw CodecError('XISF samples of type $fmt are not supported.'),
  };
  final planar = (at('pixelStorage') ?? 'Planar') == 'Planar';
  final use = c >= 3 ? 3 : 1;
  if (w * h * c * sz > data.length) throw CodecError('The XISF file is incomplete.');
  final im = Img.blank(w, h, use);
  for (var k = 0; k < use; k++) {
    final o = im.p[k];
    for (var i = 0; i < o.length; i++) {
      o[i] = rd((planar ? k * o.length + i : i * c + k) * sz);
    }
  }
  if (fmt.startsWith('Float')) _normaliseFloat(im);
  return im;
}

// ------------------------------------------------------------------ TIFF

Img decodeTiff(Uint8List b) {
  final bd = ByteData.sublistView(b);
  final e = b[0] == 0x49 ? Endian.little : Endian.big;
  final ifd = bd.getUint32(4, e);
  final tags = <int, List<int>>{};
  final cnt = bd.getUint16(ifd, e);
  for (var i = 0; i < cnt; i++) {
    final q = ifd + 2 + i * 12;
    final type = bd.getUint16(q + 2, e), n = bd.getUint32(q + 4, e);
    final sz = switch (type) { 1 || 2 => 1, 3 => 2, 4 => 4, _ => 0 };
    if (sz == 0) continue;
    final at = sz * n <= 4 ? q + 8 : bd.getUint32(q + 8, e);
    if (at + sz * n > b.length) continue;
    tags[bd.getUint16(q, e)] = [
      for (var j = 0; j < n; j++)
        switch (sz) {
          1 => b[at + j],
          2 => bd.getUint16(at + j * 2, e),
          _ => bd.getUint32(at + j * 4, e),
        }
    ];
  }
  int t(int k, int d) => tags[k]?.first ?? d;
  final w = t(256, 0), h = t(257, 0), bits = t(258, 1), spp = t(277, 1);
  final comp = t(259, 1), planar = t(284, 1) == 2, pred = t(317, 1), fmt = t(339, 1);
  if (tags.containsKey(322)) {
    throw CodecError('Tiled TIFF files are not supported. Save it with strips.');
  }
  if (!const [1, 5, 8, 32946].contains(comp)) {
    throw CodecError('This TIFF compression ($comp) is not supported. '
        'Save it uncompressed, LZW or ZIP.');
  }
  if (!(bits == 8 || bits == 16 || bits == 32) || pred > 2) {
    throw CodecError('This TIFF sample layout is not supported.');
  }
  final off = tags[273]!, len = tags[279]!;
  final rps = math.min(h, t(278, h));
  final sz = bits ~/ 8, per = planar ? 1 : spp, row = w * per * sz;
  final perPlane = (h + rps - 1) ~/ rps;
  final use = spp >= 3 ? 3 : 1;
  final im = Img.blank(w, h, use);
  final maxv = bits == 8 ? 255.0 : (bits == 16 ? 65535.0 : 4294967295.0);
  final invert = t(262, 1) == 0;
  for (var s = 0; s < off.length; s++) {
    final plane = planar ? s ~/ perPlane : 0;
    if (plane >= use) break;
    final y0 = (s % perPlane) * rps, rows = math.min(rps, h - y0);
    var d = Uint8List.sublistView(b, off[s], off[s] + len[s]);
    if (comp == 5) {
      d = _lzw(d, rows * row);
    } else if (comp != 1) {
      d = zlibDecode(d);
    }
    if (d.length < rows * row) throw CodecError('The TIFF file is incomplete.');
    if (pred == 2) {
      d = Uint8List.fromList(d);
      final pd = ByteData.sublistView(d);
      for (var y = 0; y < rows; y++) {
        for (var i = per; i < w * per; i++) {
          final q = y * row + i * sz, a = q - per * sz;
          if (sz == 1) {
            d[q] = d[q] + d[a];
          } else if (sz == 2) {
            pd.setUint16(q, (pd.getUint16(q, e) + pd.getUint16(a, e)) & 0xffff, e);
          } else {
            pd.setUint32(
                q, (pd.getUint32(q, e) + pd.getUint32(a, e)) % 4294967296, e);
          }
        }
      }
    }
    final v = ByteData.sublistView(d);
    for (var y = 0; y < rows; y++) {
      for (var x = 0; x < w; x++) {
        for (var k = 0; k < (planar ? 1 : use); k++) {
          final q = y * row + (x * per + k) * sz;
          final val = fmt == 3
              ? v.getFloat32(q, e)
              : (sz == 1
                      ? d[q]
                      : (sz == 2 ? v.getUint16(q, e) : v.getUint32(q, e))) /
                  maxv;
          im.p[planar ? plane : k][(y0 + y) * w + x] = invert ? 1 - val : val;
        }
      }
    }
  }
  if (fmt == 3) _normaliseFloat(im);
  return im;
}

Uint8List _lzw(Uint8List s, int size) {
  final out = Uint8List(size);
  final prefix = Int32List(4097), suffix = Uint8List(4097), length = Int32List(4097);
  for (var i = 0; i < 256; i++) {
    suffix[i] = i;
    length[i] = 1;
    prefix[i] = -1;
  }
  var o = 0, next = 258, width = 9, old = -1, acc = 0, n = 0, i = 0;
  while (o < size) {
    while (n < width) {
      if (i >= s.length) return out;
      acc = ((acc << 8) | s[i++]) & 0xffffff;
      n += 8;
    }
    final code = (acc >> (n - width)) & ((1 << width) - 1);
    n -= width;
    if (code == 257) break;
    if (code == 256) {
      next = 258;
      width = 9;
      old = -1;
      continue;
    }
    if (code > next || (old < 0 && code > 255)) {
      throw CodecError('The TIFF file has damaged LZW data.');
    }
    var c = code < next ? code : old;
    final extra = code < next ? 0 : 1;
    final ln = length[c] + extra;
    var q = o + length[c] - 1;
    var first = 0;
    while (c >= 0) {
      first = suffix[c];
      if (q < size) out[q] = first;
      q--;
      c = prefix[c];
    }
    if (extra == 1 && o + ln - 1 < size) out[o + ln - 1] = first;
    o += ln;
    if (old >= 0 && next < 4096) {
      prefix[next] = old;
      suffix[next] = first;
      length[next] = length[old] + 1;
      next++;
    }
    if (next + 1 >= (1 << width) && width < 12) width++;
    old = code;
  }
  return out;
}

/// Uncompressed 16-bit RGB or grey TIFF, readable everywhere.
Uint8List encodeTiff16(Img im) {
  final c = im.isColor ? 3 : 1, size = im.n * c * 2;
  const n = 12;
  final dataAt = 8 + 2 + n * 12 + 4 + 8 + 16;
  final out = Uint8List(dataAt + size);
  final bd = ByteData.sublistView(out);
  const e = Endian.little;
  bd.setUint16(0, 0x4949, e);
  bd.setUint16(2, 42, e);
  bd.setUint32(4, 8, e);
  bd.setUint16(8, n, e);
  final extra = 8 + 2 + n * 12 + 4;
  var q = 10;
  void tag(int id, int type, int count, int v) {
    bd.setUint16(q, id, e);
    bd.setUint16(q + 2, type, e);
    bd.setUint32(q + 4, count, e);
    if (type == 3 && count == 1) {
      bd.setUint16(q + 8, v, e);
    } else {
      bd.setUint32(q + 8, v, e);
    }
    q += 12;
  }

  tag(256, 4, 1, im.w);
  tag(257, 4, 1, im.h);
  tag(258, 3, c, c == 1 ? 16 : extra);
  tag(259, 3, 1, 1);
  tag(262, 3, 1, c == 1 ? 1 : 2);
  tag(273, 4, 1, dataAt);
  tag(277, 3, 1, c);
  tag(278, 4, 1, im.h);
  tag(279, 4, 1, size);
  tag(282, 5, 1, extra + 8);
  tag(283, 5, 1, extra + 16);
  tag(296, 3, 1, 2);
  for (var i = 0; i < 3; i++) {
    bd.setUint16(extra + i * 2, 16, e);
  }
  for (final o in [8, 16]) {
    bd.setUint32(extra + o, 300, e);
    bd.setUint32(extra + o + 4, 1, e);
  }
  for (var i = 0, o = dataAt; i < im.n; i++) {
    for (var k = 0; k < c; k++, o += 2) {
      bd.setUint16(o, (clamp01(im.p[k][i]) * 65535 + 0.5).floor(), e);
    }
  }
  return out;
}

// ------------------------------------------------------------------ PNG

Img decodePng(Uint8List b) {
  final bd = ByteData.sublistView(b);
  var pos = 8, w = 0, h = 0, bits = 8, type = 2, lace = 0;
  Uint8List? plte;
  final z = BytesBuilder(copy: false);
  while (pos + 8 <= b.length) {
    final n = bd.getUint32(pos);
    final id = latin1.decode(Uint8List.sublistView(b, pos + 4, pos + 8));
    final at = pos + 8;
    if (at + n > b.length) throw CodecError('The PNG file is incomplete.');
    if (id == 'IHDR') {
      w = bd.getUint32(at);
      h = bd.getUint32(at + 4);
      bits = b[at + 8];
      type = b[at + 9];
      lace = b[at + 12];
    } else if (id == 'PLTE') {
      plte = Uint8List.sublistView(b, at, at + n);
    } else if (id == 'IDAT') {
      z.add(Uint8List.sublistView(b, at, at + n));
    } else if (id == 'IEND') {
      break;
    }
    pos = at + n + 4;
  }
  if (lace != 0) throw CodecError('Interlaced PNG files are not supported.');
  final ch = switch (type) { 0 || 3 => 1, 2 => 3, 4 => 2, 6 => 4, _ => 0 };
  if (ch == 0) throw CodecError('Damaged PNG file.');
  final bpp = math.max(1, ch * bits ~/ 8), row = (w * ch * bits + 7) ~/ 8;
  final d = Uint8List.fromList(zlibDecode(z.takeBytes()));
  if (d.length < h * (row + 1)) throw CodecError('The PNG file is incomplete.');
  for (var y = 0; y < h; y++) {
    final o = y * (row + 1) + 1, f = d[o - 1], up = o - row - 1;
    for (var i = 0; i < row; i++) {
      final a = i >= bpp ? d[o + i - bpp] : 0;
      final u = y > 0 ? d[up + i] : 0;
      final c = i >= bpp && y > 0 ? d[up + i - bpp] : 0;
      int add;
      switch (f) {
        case 1:
          add = a;
        case 2:
          add = u;
        case 3:
          add = (a + u) >> 1;
        case 4:
          final p = a + u - c;
          final pa = (p - a).abs(), pu = (p - u).abs(), pc = (p - c).abs();
          add = pa <= pu && pa <= pc ? a : (pu <= pc ? u : c);
        default:
          add = 0;
      }
      d[o + i] = d[o + i] + add;
    }
  }
  final im = Img.blank(w, h, type == 0 || type == 4 ? 1 : 3);
  final mx = (1 << bits) - 1;
  for (var y = 0; y < h; y++) {
    final o = y * (row + 1) + 1;
    for (var x = 0; x < w; x++) {
      int raw(int k) {
        if (bits == 8) return d[o + x * ch + k];
        if (bits == 16) {
          final q = o + (x * ch + k) * 2;
          return d[q] << 8 | d[q + 1];
        }
        final bit = x * bits;
        return (d[o + (bit >> 3)] >> (8 - bits - (bit & 7))) & mx;
      }

      for (var k = 0; k < im.c; k++) {
        im.p[k][y * w + x] =
            type == 3 ? plte![raw(0) * 3 + k] / 255 : raw(k) / mx;
      }
    }
  }
  return im;
}

final Uint32List _crcTable = () {
  final t = Uint32List(256);
  for (var i = 0; i < 256; i++) {
    var c = i;
    for (var k = 0; k < 8; k++) {
      c = c & 1 != 0 ? 0xEDB88320 ^ (c >>> 1) : c >>> 1;
    }
    t[i] = c;
  }
  return t;
}();

Uint8List encodePng(Img im, {bool deep = false}) {
  final c = im.isColor ? 3 : 1, sz = deep ? 2 : 1;
  final bpp = c * sz, row = im.w * bpp;
  final raw = Uint8List((row + 1) * im.h);
  final cur = Uint8List(row), prev = Uint8List(row);
  // Light dither hides banding in smooth sky when reducing to 8 bits.
  final rnd = math.Random(1);
  for (var y = 0, o = 0; y < im.h; y++) {
    for (var x = 0, q = 0; x < im.w; x++) {
      for (var k = 0; k < c; k++) {
        final v = clamp01(im.p[k][y * im.w + x]);
        if (deep) {
          final t = (v * 65535 + 0.5).floor();
          cur[q++] = t >> 8;
          cur[q++] = t & 255;
        } else {
          cur[q++] = math.min(255, (v * 255 + rnd.nextDouble()).floor());
        }
      }
    }
    raw[o++] = 2; // "up" filter
    for (var i = 0; i < row; i++) {
      raw[o++] = cur[i] - prev[i];
    }
    prev.setAll(0, cur);
  }
  final out = BytesBuilder(copy: false)
    ..add([0x89, 0x50, 0x4E, 0x47, 13, 10, 26, 10]);
  void chunk(String id, Uint8List d) {
    final t = Uint8List(d.length + 12);
    final bd = ByteData.sublistView(t)..setUint32(0, d.length);
    t
      ..setAll(4, ascii.encode(id))
      ..setAll(8, d);
    var crc = 0xFFFFFFFF;
    for (var i = 4; i < t.length - 4; i++) {
      crc = _crcTable[(crc ^ t[i]) & 255] ^ (crc >>> 8);
    }
    bd.setUint32(t.length - 4, (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF);
    out.add(t);
  }

  final hd = Uint8List(13);
  ByteData.sublistView(hd)
    ..setUint32(0, im.w)
    ..setUint32(4, im.h);
  hd[8] = deep ? 16 : 8;
  hd[9] = c == 3 ? 2 : 0;
  chunk('IHDR', hd);
  chunk('sRGB', Uint8List(1));
  chunk('IDAT', zlibEncode(raw));
  chunk('IEND', Uint8List(0));
  return out.takeBytes();
}

// ------------------------------------------------------------------ JPEG

const _zig = [
  0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5, 12, 19, 26, 33, 40, //
  48, 41, 34, 27, 20, 13, 6, 7, 14, 21, 28, 35, 42, 49, 56, 57, 50, 43, 36, //
  29, 22, 15, 23, 30, 37, 44, 51, 58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, //
  54, 47, 55, 62, 63
];
const _qy = [
  16, 11, 10, 16, 24, 40, 51, 61, 12, 12, 14, 19, 26, 58, 60, 55, 14, 13, 16, //
  24, 40, 57, 69, 56, 14, 17, 22, 29, 51, 87, 80, 62, 18, 22, 37, 56, 68, //
  109, 103, 77, 24, 35, 55, 64, 81, 104, 113, 92, 49, 64, 78, 87, 103, 121, //
  120, 101, 72, 92, 95, 98, 112, 100, 103, 99
];
const _dcBits = [0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0];

/// Baseline JPEG without chroma subsampling. One Huffman table pair, built
/// from the image itself, serves all channels.
Uint8List encodeJpeg(Img src, {int quality = 95}) {
  final im = src.toRgb(), w = im.w, h = im.h;
  final sf = quality < 50 ? 5000 / quality : 200 - 2 * quality;
  final qt = [for (final q in _qy) ((q * sf + 50) / 100).floor().clamp(1, 255).toInt()];
  final cs = List.generate(8, (u) => Float64List.fromList([
        for (var x = 0; x < 8; x++)
          (u == 0 ? math.sqrt(1 / 8) : 0.5) * math.cos((2 * x + 1) * u * math.pi / 16)
      ]));
  final bw = (w + 7) ~/ 8, bh = (h + 7) ~/ 8;
  final co = Int16List(bw * bh * 3 * 64); // zigzag order
  final px = Float64List(64), tmp = Float64List(64);
  final r = im.p[0], g = im.p[1], b = im.p[2];
  for (var by = 0, o = 0; by < bh; by++) {
    for (var bx = 0; bx < bw; bx++) {
      for (var k = 0; k < 3; k++, o += 64) {
        for (var y = 0; y < 8; y++) {
          final int row = math.min(h - 1, by * 8 + y);
          for (var x = 0; x < 8; x++) {
            final int col = math.min(w - 1, bx * 8 + x);
            final i = row * w + col;
            final rr = clamp01(r[i]) * 255, gg = clamp01(g[i]) * 255;
            final bb = clamp01(b[i]) * 255;
            px[y * 8 + x] = switch (k) {
              0 => 0.299 * rr + 0.587 * gg + 0.114 * bb - 128,
              1 => -0.168736 * rr - 0.331264 * gg + 0.5 * bb,
              _ => 0.5 * rr - 0.418688 * gg - 0.081312 * bb,
            };
          }
        }
        for (var y = 0; y < 8; y++) {
          for (var u = 0; u < 8; u++) {
            final c = cs[u];
            var s = 0.0;
            for (var x = 0; x < 8; x++) {
              s += c[x] * px[y * 8 + x];
            }
            tmp[y * 8 + u] = s;
          }
        }
        for (var z = 0; z < 64; z++) {
          final n = _zig[z], u = n & 7, c = cs[n >> 3];
          var s = 0.0;
          for (var y = 0; y < 8; y++) {
            s += c[y] * tmp[y * 8 + u];
          }
          co[o + z] = (s / qt[n]).round();
        }
      }
    }
  }

  // Walks the coefficients, reporting (table, symbol, value bits, count).
  void scan(void Function(int t, int sym, int v, int n) f) {
    final dc = [0, 0, 0];
    for (var o = 0, blk = 0; o < co.length; o += 64, blk++) {
      final d = co[o] - dc[blk % 3];
      dc[blk % 3] = co[o];
      final n = d.abs().bitLength;
      f(0, n, d < 0 ? d + (1 << n) - 1 : d, n);
      var run = 0;
      for (var z = 1; z < 64; z++) {
        final v = co[o + z];
        if (v == 0) {
          run++;
          continue;
        }
        for (; run > 15; run -= 16) {
          f(1, 0xF0, 0, 0);
        }
        final m = v.abs().bitLength;
        f(1, run << 4 | m, v < 0 ? v + (1 << m) - 1 : v, m);
        run = 0;
      }
      if (run > 0) f(1, 0, 0, 0);
    }
  }

  final freq = Int32List(256);
  scan((t, s, v, n) {
    if (t == 1) freq[s]++;
  });
  final (acBits, acVals) = _huffman(freq);
  final tables = [
    (_dcBits, [for (var i = 0; i < 12; i++) i]),
    (acBits, acVals),
  ];
  final code = [Int32List(256), Int32List(256)];
  final clen = [Uint8List(256), Uint8List(256)];
  for (var t = 0; t < 2; t++) {
    var c = 0, j = 0;
    for (var l = 0; l < 16; l++) {
      for (var i = 0; i < tables[t].$1[l]; i++, j++) {
        code[t][tables[t].$2[j]] = c++;
        clen[t][tables[t].$2[j]] = l + 1;
      }
      c <<= 1;
    }
  }

  final out = BytesBuilder(copy: false);
  void seg(int m, List<int> d) =>
      out.add([0xFF, m, (d.length + 2) >> 8, (d.length + 2) & 255, ...d]);
  out.add([0xFF, 0xD8]);
  seg(0xE0, [0x4A, 0x46, 0x49, 0x46, 0, 1, 1, 1, 0, 72, 0, 72, 0, 0]);
  seg(0xDB, [0, for (final z in _zig) qt[z]]);
  seg(0xC0, [
    8, h >> 8, h & 255, w >> 8, w & 255, 3, //
    1, 0x11, 0, 2, 0x11, 0, 3, 0x11, 0
  ]);
  seg(0xC4, [0x00, ...tables[0].$1, ...tables[0].$2]);
  seg(0xC4, [0x10, ...tables[1].$1, ...tables[1].$2]);
  seg(0xDA, [3, 1, 0, 2, 0, 3, 0, 0, 63, 0]);
  var buf = Uint8List(1 << 16), len = 0, acc = 0, n = 0;
  void bits(int v, int c) {
    acc = (acc << c) | v;
    n += c;
    while (n >= 8) {
      n -= 8;
      final x = (acc >> n) & 255;
      if (len + 2 > buf.length) {
        buf = Uint8List(buf.length * 2)..setAll(0, buf);
      }
      buf[len++] = x;
      if (x == 255) buf[len++] = 0;
    }
    acc &= (1 << n) - 1;
  }

  scan((t, s, v, c) {
    bits(code[t][s], clen[t][s]);
    if (c > 0) bits(v, c);
  });
  if (n > 0) bits((1 << (8 - n)) - 1, 8 - n);
  out
    ..add(Uint8List.sublistView(buf, 0, len))
    ..add([0xFF, 0xD9]);
  return out.takeBytes();
}

/// Optimal code lengths limited to 16 bits, as described in the JPEG standard.
(List<int>, List<int>) _huffman(Int32List freq) {
  final f = Int32List(257)..setAll(0, freq);
  f[256] = 1; // reserves the all-ones code
  final size = Int32List(257), other = Int32List(257)..fillRange(0, 257, -1);
  while (true) {
    var a = -1, b = -1;
    for (var i = 0; i < 257; i++) {
      if (f[i] == 0) continue;
      if (a < 0 || f[i] <= f[a]) {
        b = a;
        a = i;
      } else if (b < 0 || f[i] <= f[b]) {
        b = i;
      }
    }
    if (b < 0) break;
    f[a] += f[b];
    f[b] = 0;
    var i = a;
    size[i]++;
    while (other[i] >= 0) {
      i = other[i];
      size[i]++;
    }
    other[i] = b;
    i = b;
    size[i]++;
    while (other[i] >= 0) {
      i = other[i];
      size[i]++;
    }
  }
  final bits = List.filled(64, 0);
  for (final s in size) {
    if (s > 0) bits[s]++;
  }
  for (var i = 63; i > 16; i--) {
    while (bits[i] > 0) {
      var j = i - 2;
      while (bits[j] == 0) {
        j--;
      }
      bits[i] -= 2;
      bits[i - 1]++;
      bits[j + 1] += 2;
      bits[j]--;
    }
  }
  var last = 16;
  while (bits[last] == 0) {
    last--;
  }
  bits[last]--;
  final vals = <int>[];
  for (var l = 1; l < 64; l++) {
    for (var i = 0; i < 256; i++) {
      if (size[i] == l) vals.add(i);
    }
  }
  return (bits.sublist(1, 17), vals);
}
