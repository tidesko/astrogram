import 'dart:math' as math;
import 'dart:typed_data';

/// Small pure-Dart zlib decoder, used where dart:io is not available.
Uint8List inflateZlib(Uint8List src) => _Inflate(src, 2).run();

/// A valid zlib stream made of uncompressed blocks.
Uint8List storeZlib(Uint8List d) {
  final out = BytesBuilder(copy: false)..add([0x78, 0x01]);
  var i = 0;
  do {
    final n = math.min(65535, d.length - i);
    out.add([
      i + n >= d.length ? 1 : 0,
      n & 255,
      n >> 8,
      ~n & 255,
      (~n >> 8) & 255
    ]);
    out.add(Uint8List.sublistView(d, i, i + n));
    i += n;
  } while (i < d.length);
  var a = 1, b = 0;
  for (var j = 0; j < d.length;) {
    final e = math.min(d.length, j + 3800);
    for (; j < e; j++) {
      a += d[j];
      b += a;
    }
    a %= 65521;
    b %= 65521;
  }
  out.add([b >> 8, b & 255, a >> 8, a & 255]);
  return out.takeBytes();
}

class _Huff {
  final Uint16List count = Uint16List(16);
  final Uint16List sym;
  _Huff(List<int> len) : sym = Uint16List(len.length) {
    for (final l in len) {
      count[l]++;
    }
    count[0] = 0;
    final off = Uint16List(17);
    for (var i = 1; i < 16; i++) {
      off[i + 1] = off[i] + count[i];
    }
    for (var s = 0; s < len.length; s++) {
      if (len[s] != 0) sym[off[len[s]]++] = s;
    }
  }
}

class _Inflate {
  final Uint8List s;
  int pos, _bits = 0, _n = 0;
  Uint8List out = Uint8List(1 << 16);
  int len = 0;
  _Inflate(this.s, this.pos);

  int bit() {
    if (_n == 0) {
      if (pos >= s.length) throw const FormatException('Truncated data');
      _bits = s[pos++];
      _n = 8;
    }
    final b = _bits & 1;
    _bits >>= 1;
    _n--;
    return b;
  }

  int bits(int c) {
    var v = 0;
    for (var i = 0; i < c; i++) {
      v |= bit() << i;
    }
    return v;
  }

  int decode(_Huff h) {
    var code = 0, first = 0, index = 0;
    for (var l = 1; l < 16; l++) {
      code |= bit();
      final c = h.count[l];
      if (code - c < first) return h.sym[index + code - first];
      index += c;
      first = (first + c) << 1;
      code <<= 1;
    }
    throw const FormatException('Bad compressed data');
  }

  void put(int b) {
    if (len == out.length) out = Uint8List(len * 2)..setAll(0, out);
    out[len++] = b;
  }

  static const _lb = [
    3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, //
    67, 83, 99, 115, 131, 163, 195, 227, 258
  ];
  static const _le = [
    0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, //
    5, 5, 5, 5, 0
  ];
  static const _db = [
    1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, //
    769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577
  ];
  static const _de = [
    0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, //
    11, 11, 12, 12, 13, 13
  ];
  static const _order = [
    16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15 //
  ];

  Uint8List run() {
    var last = false;
    while (!last) {
      last = bit() == 1;
      final type = bits(2);
      if (type == 0) {
        _n = 0;
        final n = s[pos] | s[pos + 1] << 8;
        pos += 4;
        for (var i = 0; i < n; i++) {
          put(s[pos++]);
        }
        continue;
      }
      if (type == 3) throw const FormatException('Bad compressed data');
      _Huff lit, dist;
      if (type == 1) {
        lit = _Huff([
          for (var i = 0; i < 288; i++) i < 144 ? 8 : (i < 256 ? 9 : (i < 280 ? 7 : 8))
        ]);
        dist = _Huff(List.filled(30, 5));
      } else {
        final nl = bits(5) + 257, nd = bits(5) + 1, nc = bits(4) + 4;
        final cl = List.filled(19, 0);
        for (var i = 0; i < nc; i++) {
          cl[_order[i]] = bits(3);
        }
        final h = _Huff(cl);
        final l = <int>[];
        while (l.length < nl + nd) {
          final c = decode(h);
          if (c < 16) {
            l.add(c);
          } else {
            final v = c == 16 ? l.last : 0;
            final rep = c == 16 ? 3 + bits(2) : (c == 17 ? 3 + bits(3) : 11 + bits(7));
            for (var i = 0; i < rep; i++) {
              l.add(v);
            }
          }
        }
        lit = _Huff(l.sublist(0, nl));
        dist = _Huff(l.sublist(nl));
      }
      while (true) {
        final c = decode(lit);
        if (c == 256) break;
        if (c < 256) {
          put(c);
          continue;
        }
        final n = _lb[c - 257] + bits(_le[c - 257]);
        final ds = decode(dist);
        final back = _db[ds] + bits(_de[ds]);
        for (var i = 0; i < n; i++) {
          put(out[len - back]);
        }
      }
    }
    return Uint8List.sublistView(out, 0, len);
  }
}
