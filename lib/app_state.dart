import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter/widgets.dart';

import 'engine/codecs.dart';
import 'engine/img.dart';
import 'engine/neural.dart';
import 'engine/processes.dart';

/// One applied process. [doc] becomes null when memory runs short; the text
/// stays so the processing log is always complete.
class HistoryEntry {
  final String title;
  final String procId;
  Doc? doc;
  HistoryEntry(this.title, this.procId, this.doc);
}

class Frame {
  final ui.Image image;
  final List<Int32List> hist;
  Frame(this.image, this.hist);
}

enum SaveFormat {
  jpg('JPEG', 'jpg', 'For sharing'),
  png8('PNG 8-bit', 'png', 'For the web, no compression loss'),
  png16('PNG 16-bit', 'png', 'Full tonal range'),
  tiff16('TIFF 16-bit', 'tif', 'For Photoshop, Affinity, GIMP'),
  fits('FITS 32-bit float', 'fits', 'For PixInsight and Siril');

  final String label, ext, note;
  const SaveFormat(this.label, this.ext, this.note);
}

// ---- Work that runs outside the UI thread. Top-level so it can be sent there.

typedef _RenderJob = ({
  Doc doc,
  String? proc,
  Map<String, double> values,
  double scale,
  List<Stf>? stf,
  bool linked,
  bool autoStretch,
  bool stars,
  Offset? cut,
  List<(String, Map<String, double>)> tail,
  AiModels? ai,
});
typedef _Pixels = ({Uint8List rgba, int w, int h, List<Int32List> hist});

/// Position and side of the square shown in detail view.
(int, int, int) _window(Img im, Offset c) {
  final s = math.min(700, math.min(im.w, im.h));
  return (
    (c.dx * im.w - s / 2).round().clamp(0, im.w - s).toInt(),
    (c.dy * im.h - s / 2).round().clamp(0, im.h - s).toInt(),
    s,
  );
}

Future<_Pixels> _render(_RenderJob j) async {
  var d = j.doc;
  if (j.proc != null) {
    d = await runStep(j.proc!, d, j.values, scale: j.scale, ai: j.ai);
  }
  d = await runAll(d, j.tail, scale: j.scale);
  var im = j.stars && d.stars != null ? d.stars! : d.img;
  List<Stf>? stf;
  if (d.linear && j.autoStretch) {
    stf = j.stf ?? Stf.forImage(im, linked: j.linked);
  }
  if (j.cut != null) {
    final (x, y, s) = _window(im, j.cut!);
    im = im.crop(x, y, s, s);
  }
  im = im.bin((math.max(im.w, im.h) / 1600).ceil());
  final px = toRgba(im, stf: stf);
  return (rgba: px, w: im.w, h: im.h, hist: histogram(px));
}

Future<Doc> _apply((Doc, String, Map<String, double>, AiModels?) a) =>
    runStep(a.$2, a.$1, a.$3, ai: a.$4);

Future<Doc> _applyAll((Doc, List<(String, Map<String, double>)>) a) =>
    runAll(a.$1, a.$2);

Doc _shrink((Doc, int) a) {
  final d = a.$1, f = a.$2;
  return d.withImg(d.img.bin(f), stars: d.stars?.bin(f));
}

Img? _decode(Uint8List b) => decodeAstro(b);

List<_Pixels> _thumbs((Doc, List<Map<String, double>>) a) => [
      for (final v in a.$2)
        () {
          final im = applyPalette(a.$1, v);
          return (rgba: toRgba(im), w: im.w, h: im.h, hist: const <Int32List>[]);
        }()
    ];

Uint8List _encode((Img, SaveFormat, List<String>) a) => switch (a.$2) {
      SaveFormat.jpg => encodeJpeg(a.$1),
      SaveFormat.png8 => encodePng(a.$1),
      SaveFormat.png16 => encodePng(a.$1, deep: true),
      SaveFormat.tiff16 => encodeTiff16(a.$1),
      SaveFormat.fits => encodeFits(a.$1, history: a.$3),
    };

class AppState extends ChangeNotifier {
  final List<HistoryEntry> history = [];
  int cursor = -1;

  Preset preset = presets.first;

  /// Easy mode runs every step by itself and only asks for the look.
  bool easy = true;

  /// Name of the step running automatically, and how far along it is.
  String? autoStep;
  double autoProgress = 0;
  bool easyReady = false;
  Map<String, double> easyValues = easyDefaults();

  /// 0 is Open, 1..n are the processes, n + 1 is Save.
  int step = 0;

  final Map<String, Map<String, double>> _values = {};
  String fileName = '';

  Frame? after, before;
  List<ui.Image> thumbs = [];
  bool working = false, previewing = false;
  bool autoStretch = true, showBefore = false, previewOn = true;

  /// 100 % preview of a small area, at this relative position.
  bool detail = false;
  Offset center = const Offset(0.5, 0.5);

  /// False right after applying, so the same step is not previewed twice.
  bool _pending = true;

  String? error, notice;

  // Files waiting to be combined as a narrowband set.
  final Map<String, Img> slots = {};

  Doc? _proxy;
  double _proxyScale = 1;
  Timer? _timer;
  int _ticket = 0;
  String _thumbKey = '';

  Doc? get doc => cursor < 0 ? null : history[cursor].doc;
  int get lastStep => preset.order.length + 1;
  Proc? get proc =>
      step >= 1 && step < lastStep ? procById(preset.order[step - 1]) : null;
  bool get calibrated =>
      history.take(cursor + 1).any((h) => h.procId == 'color');
  bool wasApplied(String id) =>
      history.take(cursor + 1).any((h) => h.procId == id);

  Map<String, double> valuesOf(Proc p) =>
      _values.putIfAbsent(p.id, () => p.defaults(doc));

  /// Why the current process cannot run, or null.
  String? get blocked {
    final d = doc, p = easy ? null : proc;
    if (d == null || p == null) return null;
    if ((p.id == 'startune' || p.id == 'recombine') && d.stars == null) {
      return 'There is no star layer. Run Separate stars first, or skip this step.';
    }
    if (p.id == 'separate' && d.stars != null) {
      return 'The stars are already separated.';
    }
    if (p.id == 'separate' && d.linear) {
      return 'Stretch the image before separating the stars.';
    }
    return null;
  }

  String? get paletteNote {
    final d = doc;
    if (d == null) return null;
    if (easy && easyValues['galaxy'] == 1) {
      return 'This looks like a galaxy or star cluster, so its natural colours '
          'are used. The other palettes are made for glowing gas nebulae.';
    }
    if (!d.narrowband) {
      return 'Ha comes from red and OIII from green and blue. A colour '
          'camera cannot record SII separately, so SII is imitated from Ha.';
    }
    return d.realSii
        ? null
        : 'No SII file was loaded, so SII is imitated from Ha.';
  }

  String? get advice {
    final d = doc, p = proc;
    if (d == null || p == null) return null;
    if (p.wantsLinear && !d.linear) {
      return 'This image is already stretched. This step is meant for linear '
          'data, so use it lightly or skip it.';
    }
    if (p.id == 'palette') {
      if (d.linear) return 'Stretch the image first for a useful palette.';
      return paletteNote;
    }
    return null;
  }

  AiModels? _ai;
  bool _aiTried = false;

  /// Loads the networks once. Browsers lack fast vector maths, so the classic
  /// methods are used there.
  Future<AiModels?> _models() async {
    if (_aiTried || kIsWeb) return _ai;
    _aiTried = true;
    try {
      Future<Uint8List> get(String n) async {
        final d = await rootBundle.load('assets/models/$n.bin');
        return Uint8List.fromList(
            d.buffer.asUint8List(d.offsetInBytes, d.lengthInBytes));
      }

      _ai = AiModels(await get('stars'), await get('denoise'));
    } catch (_) {
      _ai = null; // the classic methods still work
    }
    return _ai;
  }

  // ---------------------------------------------------------------- Opening

  /// True when the last file had only 8 bits per channel. Such files (JPEG
  /// and PNG exports from the telescope app) are stretched already.
  bool _shallow = false;

  Future<Img?> _pick() async {
    final files = await FilePicker.pickFiles();
    if (files.isEmpty) return null;
    final f = files.first;
    final bytes = await f.readAsBytes();
    fileName = f.name.replaceAll(RegExp(r'\.[^.]*$'), '');
    final im = await compute(_decode, bytes);
    _shallow = im == null ||
        (bytes[0] == 0x89 && bytes.length > 24 && bytes[24] <= 8);
    if (im != null) return im;
    // JPEG, WebP and other everyday formats.
    try {
      final codec = await ui.instantiateImageCodec(bytes);
      final image = (await codec.getNextFrame()).image;
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final px = data!.buffer.asUint8List();
      final out = Img.blank(image.width, image.height, 3);
      for (var i = 0; i < out.n; i++) {
        for (var k = 0; k < 3; k++) {
          out.p[k][i] = px[i * 4 + k] / 255;
        }
      }
      image.dispose();
      return out;
    } catch (_) {
      throw CodecError('This file type is not supported. '
          'Use FITS, XISF, TIFF, PNG or JPEG.');
    }
  }

  Future<void> openImage() => _guard(() async {
        final im = await _pick();
        if (im != null) await _use(im);
      });

  Future<void> _use(Img im) async {
    _start(Doc(im.toRgb(), linear: _looksLinear(im)));
    if (easy) await _autoProcess();
  }

  /// Opens an image that is already in memory.
  Future<void> openPixels(Img im, String name) => _guard(() async {
        fileName = name;
        _shallow = false;
        await _use(im);
      });

  Future<void> openSlot(String band) => _guard(() async {
        final im = await _pick();
        if (im == null) return;
        slots[band] = Img(im.w, im.h, [im.c >= 3 ? im.intensity() : im.p[0]]);
      });

  Future<void> combineSlots() async {
    if (_combine() && easy) await _guard(_autoProcess);
  }

  bool _combine() {
    final h = slots['Ha'], o = slots['OIII'], s = slots['SII'];
    if (h == null || o == null) return false;
    if ([o, if (s != null) s].any((x) => x.w != h.w || x.h != h.h)) {
      error = 'The files have different sizes. Register them to each other '
          'first (StarAlignment in PixInsight, or Siril).';
      notifyListeners();
      return false;
    }
    final im = Img(h.w, h.h, [h.p[0], o.p[0], (s ?? h).p[0]]);
    slots.clear();
    _start(Doc(im,
        linear: _looksLinear(im), narrowband: true, realSii: s != null));
    return true;
  }

  /// Unstretched deep-sky data is almost black.
  bool _looksLinear(Img im) =>
      !_shallow && Stats.of(im.intensity()).median < 0.12;

  void _start(Doc d) {
    history
      ..clear()
      ..add(HistoryEntry('Opened $fileName, ${d.img.w} × ${d.img.h}', 'open', d));
    cursor = 0;
    _values.clear();
    detail = false;
    center = const Offset(0.5, 0.5);
    step = 0;
    easyReady = false;
    easyValues = easyDefaults();
    preset = d.linear ? presets.first : stretchedPreset;
    _docChanged();
  }

  void setLinear(bool v) {
    final d = doc;
    if (d == null) return;
    history[cursor].doc = Doc(d.img,
        stars: d.stars, linear: v, narrowband: d.narrowband, realSii: d.realSii);
    preset = v ? presets.first : stretchedPreset;
    _values.clear();
    _docChanged();
  }

  Future<void> halve() => _guard(() async {
        final d = doc;
        if (d == null) return;
        _push('Resampled to half size (IntegerResample)', 'resample',
            await compute(_shrink, (d, 2)));
      });

  // ------------------------------------------------------------- Easy mode

  Future<void> _autoProcess() async {
    // Very large images are halved so a phone can cope.
    while (doc!.img.n > easyMaxPixels) {
      _push('Resampled to half size (IntegerResample)', 'resample',
          await compute(_shrink, (doc!, 2)), refresh: false);
    }
    final steps = easyHead(doc!);
    for (var i = 0; i < steps.length; i++) {
      final (id, v) = steps[i];
      final p = procById(id);
      autoStep = p.name;
      autoProgress = i / steps.length;
      notifyListeners();
      try {
        final r = await compute(_apply, (doc!, id, v, await _models()));
        _push(_describe(p, v), id, r, refresh: false);
      } on ProcessError {
        // For example no empty sky to sample. The rest still works.
        continue;
      }
    }
    autoStep = null;
    easyReady = true;
    // Mapped palettes make no sense for a galaxy, so start with its own colours.
    final galaxy = await compute(looksBroadband, doc!);
    easyValues['galaxy'] = galaxy ? 1 : 0;
    if (galaxy) easyValues['palette'] = 9;
    _syncTail();
    await _makeProxy();
    schedule(now: true);
  }

  Future<void> rerunAuto() => _guard(() async {
        if (history.isEmpty || history.first.doc == null) return;
        cursor = 0;
        easyReady = false;
        easy = true;
        detail = false;
        await _autoProcess();
      });

  void _syncTail() {
    for (final (id, v) in easyTail(easyValues)) {
      _values[id] = v;
    }
  }

  void setEasy(String id, double v) {
    easyValues[id] = v;
    _syncTail();
    schedule(now: id == 'palette');
    notifyListeners();
  }

  void resetEasy() {
    easyValues = {
      ...easyDefaults(),
      for (final k in const ['palette', 'galaxy']) k: easyValues[k] ?? 0,
    };
    _syncTail();
    schedule(now: true);
    notifyListeners();
  }

  /// Hands over to the step list, keeping everything chosen so far.
  void adjustSteps() {
    if (working) return;
    easy = false;
    if (doc == null) {
      notifyListeners();
      return;
    }
    // Easy mode previews at a smaller size, so rebuild the preview source.
    _makeProxy().then((_) =>
        goTo(easyReady ? preset.order.indexOf('palette') + 1 : 0));
  }

  void backToEasy() {
    if (working) return;
    if (history.isEmpty) {
      easy = true;
      notifyListeners();
    } else {
      rerunAuto();
    }
  }

  // ------------------------------------------------------------ Navigation

  void goTo(int s) {
    if (doc == null || working) return;
    step = s.clamp(0, lastStep);
    error = null;
    notice = null;
    // Fine detail can only be judged at full size.
    detail = proc?.local ?? false;
    showBefore = false;
    _pending = proc == null || !wasApplied(proc!.id);
    schedule(now: true);
    notifyListeners();
  }

  void setPreset(Preset p) {
    final id = proc?.id;
    final atEnd = step == lastStep;
    preset = p;
    if (id != null) step = p.order.indexOf(id) + 1;
    if (atEnd) step = lastStep;
    notifyListeners();
  }

  void setValue(String id, double v) {
    final p = proc;
    if (p == null) return;
    valuesOf(p)[id] = v;
    _pending = true;
    schedule();
    notifyListeners();
  }

  void resetValues() {
    final p = proc;
    if (p == null) return;
    _values.remove(p.id);
    _pending = true;
    schedule();
    notifyListeners();
  }

  void toggle({bool? stretch, bool? beforeView, bool? preview, bool? zoom}) {
    autoStretch = stretch ?? autoStretch;
    previewOn = preview ?? previewOn;
    detail = zoom ?? detail;
    showBefore = beforeView ?? showBefore;
    if (beforeView == null) schedule(now: true);
    notifyListeners();
  }

  void inspect(Offset at) {
    center = at;
    detail = true;
    schedule(now: true);
    notifyListeners();
  }

  // -------------------------------------------------------------- Applying

  Future<void> applyCurrent({required bool advance}) => _guard(() async {
        final d = doc, p = proc;
        if (d == null || p == null || blocked != null) return;
        final v = Map.of(valuesOf(p));
        final r = await compute(_apply, (d, p.id, v, await _models()));
        // Start clean afterwards: applying the same crop twice would hurt.
        _values.remove(p.id);
        _pending = false;
        _push(_describe(p, v), p.id, r, refresh: !advance);
        if (advance) {
          working = false;
          await _makeProxy();
          goTo(step + 1);
        }
      });

  String _describe(Proc p, Map<String, double> v) {
    final parts = [
      for (final q in p.params)
        if (q.when == null || q.when!(v))
          '${q.label}: ${q.choices != null ? q.choices![v[q.id]!.round()] : q.toggle ? (v[q.id]! > 0.5 ? 'on' : 'off') : v[q.id]!.toStringAsFixed(q.decimals)}'
    ];
    return '${p.name} [${p.piName}] ${parts.join(', ')}';
  }

  void _push(String title, String id, Doc d, {bool refresh = true}) {
    history.removeRange(cursor + 1, history.length);
    history.add(HistoryEntry(title, id, d));
    cursor = history.length - 1;
    // Drop the oldest snapshots first, always keeping the original.
    const limit = kIsWeb ? 500 * 1024 * 1024 : 900 * 1024 * 1024;
    var total = history.fold<int>(0, (s, h) => s + (h.doc?.bytes ?? 0));
    for (var i = 1; i < cursor - 1 && total > limit; i++) {
      total -= history[i].doc?.bytes ?? 0;
      history[i].doc = null;
    }
    if (refresh) _docChanged();
  }

  void restore(int i) {
    if (working || i < 0 || i >= history.length || history[i].doc == null) return;
    cursor = i;
    _docChanged();
  }

  bool get canUndo => cursor > 0 && history[cursor - 1].doc != null;
  bool get canRedo =>
      cursor >= 0 && cursor < history.length - 1 && history[cursor + 1].doc != null;

  String get log => [
        for (var i = 0; i <= cursor; i++) '${i + 1}. ${history[i].title}'
      ].join('\n');

  // ---------------------------------------------------------------- Saving

  Future<void> save(SaveFormat f, {bool starsOnly = false}) => _guard(() async {
        final d = doc;
        if (d == null) return;
        final lines = [for (var i = 0; i <= cursor; i++) history[i].title];
        var out = d;
        if (easy && easyReady) {
          final tail = easyTail(easyValues);
          out = await compute(_applyAll, (d, tail));
          lines.addAll([for (final (id, v) in tail) _describe(procById(id), v)]);
        }
        final im = starsOnly ? d.stars! : out.img;
        final bytes = await compute(_encode, (im, f, lines));
        await _store('${fileName}_${starsOnly ? 'stars' : 'processed'}.${f.ext}', bytes);
      });

  Future<void> saveLog() => _guard(
      () => _store('${fileName}_log.txt', Uint8List.fromList(utf8.encode(log))));

  Future<void> _store(String name, Uint8List bytes) async {
    final to = await FilePicker.saveFile(fileName: name, bytes: bytes);
    // Browsers start a download and may not report a location.
    if (to != null || kIsWeb) notice = 'Saved $name';
  }

  // --------------------------------------------------------------- Preview

  Future<void> _guard(Future<void> Function() f) async {
    if (working) return;
    working = true;
    error = null;
    notice = null;
    notifyListeners();
    try {
      await f();
    } catch (e) {
      error = '$e';
    }
    working = false;
    notifyListeners();
  }

  Future<void> _docChanged() async {
    _proxy = null;
    notifyListeners();
    await _makeProxy();
    schedule(now: true);
  }

  /// Images above 2.5 megapixels are previewed at reduced size.
  Future<void> _makeProxy() async {
    final d = doc;
    if (d == null) return;
    // Easy mode previews five steps at once, so it uses a smaller copy.
    final f = math.sqrt(d.img.n / (easy ? 1.0e6 : 2.5e6)).ceil();
    final p = f <= 1 ? d : await compute(_shrink, (d, f));
    if (!identical(d, doc)) return;
    _proxy = p;
    _proxyScale = f <= 1 ? 1 : 1 / f;
  }

  void schedule({bool now = false}) {
    _timer?.cancel();
    _timer = Timer(Duration(milliseconds: now ? 0 : 220), _preview);
  }

  bool _running = false, _again = false;

  Future<void> _preview() async {
    final easyLook = easy && easyReady;
    if (easy && !easyReady && working) return;
    if (_running) {
      _again = true; // only the newest request matters
      return;
    }
    final d = doc;
    if (d == null || working) return;
    _running = true;
    previewing = true;
    notifyListeners();
    final ticket = ++_ticket;
    try {
      if (_proxy == null) await _makeProxy();
      final p = easy ? null : proc;
      var src = _proxy ?? d;
      var scale = _proxyScale;
      List<Stf>? stf;
      final linked = calibrated || p?.id == 'color';
      // Steps that measure the whole image must see all of it, even when only
      // a detail is on screen. Purely local ones can work on the detail.
      final cropFirst = detail && !easyLook && (p == null || p.local);
      if (cropFirst) {
        if (d.linear) stf = Stf.forImage(src.img, linked: linked);
        src = _cut(d);
        scale = 1;
      }
      final stars = p?.showsStars ?? false;
      final ai = await _models();
      _RenderJob job(bool run) => (
            doc: src,
            proc: run ? p?.id : null,
            values: run && p != null ? Map.of(valuesOf(p)) : const {},
            scale: scale,
            stf: stf,
            linked: linked,
            autoStretch: autoStretch,
            stars: stars,
            cut: detail && !cropFirst ? center : null,
            tail: run && easyLook ? easyTail(easyValues) : const [],
            ai: ai,
          );
      // Easy mode compares with the photo as it was opened.
      final first = history.first.doc;
      final b = easyLook && first != null
          ? await _frame(await compute(_render, (
              doc: first,
              proc: null,
              values: const <String, double>{},
              scale: 1.0,
              stf: null,
              linked: false,
              autoStretch: true,
              stars: false,
              cut: detail ? center : null,
              tail: const <(String, Map<String, double>)>[],
              ai: null,
            )))
          : await _frame(await compute(_render, job(false)));
      Frame? a;
      if (easyLook ||
          (p != null && previewOn && _pending && blocked == null)) {
        a = await _frame(await compute(_render, job(true)));
      }
      if (ticket == _ticket) {
        final old = [before, after];
        before = b;
        after = a;
        _release([for (final f in old) if (f != null) f.image]);
      }
      if (easyLook || p?.id == 'palette') await _makeThumbs();
    } catch (e) {
      error = '$e';
    }
    _running = false;
    previewing = false;
    notifyListeners();
    if (_again) {
      _again = false;
      schedule(now: true);
    }
  }

  Doc _cut(Doc d) {
    final (x, y, s) = _window(d.img, center);
    return d.withImg(d.img.crop(x, y, s, s), stars: d.stars?.crop(x, y, s, s));
  }

  Future<void> _makeThumbs() async {
    final d = _proxy;
    if (d == null) return;
    // Each preview uses the settings that picking that palette would give.
    final v = [
      for (var k = 0; k < 10; k++)
        easy
            ? easyTail({...easyValues, 'palette': k.toDouble()}).first.$2
            : {...valuesOf(procById('palette')), 'palette': k.toDouble()}
    ];
    final key = '$cursor ${identityHashCode(d)} $v';
    if (key == _thumbKey) return;
    final f = math.max(1, (math.min(d.img.w, d.img.h) / 160).ceil());
    final small = Doc(d.img.bin(f),
        linear: d.linear, narrowband: d.narrowband, realSii: d.realSii);
    final px = await compute(_thumbs, (small, v));
    final next = <ui.Image>[];
    for (final p in px) {
      next.add(await _image(p));
    }
    final old = thumbs;
    thumbs = next;
    _thumbKey = key;
    _release(old);
  }

  void _release(List<ui.Image> old) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final i in old) {
        i.dispose();
      }
    });
  }

  Future<ui.Image> _image(_Pixels p) {
    final c = Completer<ui.Image>();
    ui.decodeImageFromPixels(
        p.rgba, p.w, p.h, ui.PixelFormat.rgba8888, c.complete);
    return c.future;
  }

  Future<Frame> _frame(_Pixels p) async => Frame(await _image(p), p.hist);

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}
