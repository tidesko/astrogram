import 'dart:math' as math;
import 'dart:typed_data';

import 'filters.dart';
import 'img.dart';
import 'neural.dart';

/// Everything a process can read or change.
class Doc {
  final Img img;

  /// Stars-only layer, present between star separation and recombination.
  final Img? stars;

  /// True until the image has been permanently stretched.
  final bool linear;

  /// True when the planes hold Ha, OIII, SII instead of red, green, blue.
  final bool narrowband;

  /// False when a narrowband set was loaded without a real SII file.
  final bool realSii;

  const Doc(this.img,
      {this.stars,
      this.linear = true,
      this.narrowband = false,
      this.realSii = false});

  Doc withImg(Img i, {bool? linear, Img? stars, bool dropStars = false}) =>
      Doc(i,
          stars: dropStars ? null : (stars ?? this.stars),
          linear: linear ?? this.linear,
          narrowband: narrowband,
          realSii: realSii);

  /// After palette mapping the planes are ordinary RGB again.
  Doc asRgb(Img i) => Doc(i, stars: stars, linear: linear);

  int get bytes => img.bytes + (stars?.bytes ?? 0);
}

class ProcessError implements Exception {
  final String message;
  ProcessError(this.message);
  @override
  String toString() => message;
}

/// Thrown by an automatic step that found nothing to do for this photo.
class NotNeeded extends ProcessError {
  NotNeeded() : super('Not needed for this photo.');
}

class Param {
  final String id, label;
  final double min, max, def;
  final int decimals;
  final List<String>? choices;
  final bool toggle;
  final String? help;

  /// Shown only when this returns true for the current values.
  final bool Function(Map<String, double>)? when;

  const Param(this.id, this.label, this.min, this.max, this.def,
      {this.decimals = 2, this.help, this.when})
      : choices = null,
        toggle = false;
  const Param.toggle(this.id, this.label, bool on, {this.help, this.when})
      : min = 0,
        max = 1,
        def = on ? 1 : 0,
        decimals = 0,
        choices = null,
        toggle = true;
  const Param.choice(this.id, this.label, this.choices, this.def,
      {this.help, this.when})
      : min = 0,
        max = 0,
        decimals = 0,
        toggle = false;
}

class Proc {
  final String id, name, piName, blurb;
  final List<Param> params;

  /// Acts on fine detail, so a 100 % preview tells more than a fitted one.
  final bool local;

  /// Meant for linear data only.
  final bool wantsLinear;

  /// Previews the stars-only layer instead of the main image.
  final bool showsStars;

  const Proc(this.id, this.name, this.piName, this.blurb, this.params,
      {this.local = false, this.wantsLinear = false, this.showsStars = false});

  Map<String, double> defaults(Doc? d) {
    final v = {for (final p in params) p.id: p.def};
    if (id == 'stretch' && (d?.narrowband ?? false)) v['linked'] = 0;
    if (id == 'color' && (d?.narrowband ?? false)) v['white'] = 2;
    if (id == 'color' && d != null && !d.linear) v['white'] = 2;
    return v;
  }
}

bool _ai(Map<String, double> v) => v['ai']! > 0.5;
bool _classic(Map<String, double> v) => !_ai(v);
bool _m1(Map<String, double> v) => v['mode'] == 1;
bool _abe(Map<String, double> v) => v['model'] == 0;
bool _dbe(Map<String, double> v) => v['model'] == 1;
bool _custom(Map<String, double> v) => v['palette'] == 10;
bool _mapped(Map<String, double> v) => v['palette'] != 9;
bool _green(Map<String, double> v) =>
    const [0.0, 6.0, 9.0, 10.0].contains(v['palette']);

/// Palettes shown first; the others sit behind "More palettes".
const mainPalettes = [0, 1, 2, 3, 6, 9];

const paletteNames = [
  'Hubble SHO',
  'Dynamic SHO',
  'HOO bicolour',
  'Dynamic HOO',
  'HSO',
  'HOS (CFHT)',
  'OHS',
  'OSH',
  'SOH',
  'Natural RGB',
  'Custom',
];

/// Step orders the user can pick between.
class Preset {
  final String name, note;
  final List<String> order;
  const Preset(this.name, this.note, this.order);
}

const presets = [
  Preset('Full workflow', 'Gradients first, sharpen before noise reduction, '
      'palette before enhancement', [
    'crop', 'background', 'color', 'deconv', 'denoise', 'stretch', 'separate', //
    'startune', 'palette', 'detail', 'curves', 'recombine', 'finish',
  ]),
  Preset('Quick workflow', 'Calibrate first, gradients on the starless image, '
      'palette near the end', [
    'color', 'crop', 'denoise', 'deconv', 'stretch', 'separate', 'startune', //
    'background', 'curves', 'detail', 'palette', 'recombine', 'finish',
  ]),
  stretchedPreset,
];

/// For JPEG and PNG exports, where the telescope app stretched the data.
/// Deconvolution and stretching need linear data, so they are left out.
const stretchedPreset = Preset('Stretched photo (JPEG)',
    'For finished exports, for example from the Seestar app', [
  'crop', 'background', 'color', 'denoise', 'separate', 'startune', //
  'palette', 'detail', 'curves', 'recombine', 'finish',
]);

/// All processes. [presets] decides the order they are shown in.
const workflow = <Proc>[
  Proc(
      'color',
      'Colour calibration',
      'BackgroundNeutralization + ColorCalibration',
      'Makes the sky background neutral grey, then balances the channels so '
          'the average star is white.',
      [
        Param.choice('white', 'White reference',
            ['Stars', 'Whole image', 'Background only'], 0),
        Param('amount', 'Amount', 0, 1, 1),
      ],
      ),
  Proc('crop', 'Crop', 'DynamicCrop',
      'Trim ragged stacking edges before they mislead the later steps.', [
    Param('l', 'Left %', 0, 45, 0, decimals: 1),
    Param('r', 'Right %', 0, 45, 0, decimals: 1),
    Param('t', 'Top %', 0, 45, 0, decimals: 1),
    Param('b', 'Bottom %', 0, 45, 0, decimals: 1),
    Param.choice('rot', 'Rotate', ['0°', '90°', '180°', '270°'], 0),
    Param.toggle('mirror', 'Mirror', false),
  ]),
  Proc(
      'denoise',
      'Noise reduction',
      'Non-local means + MultiscaleLinearTransform',
      'Removes noise while filaments and stars stay sharp. Check it zoomed in.',
      [
        Param.toggle('ai', 'AI noise reduction', true,
            help: 'A neural network that runs on this device.'),
        Param('lum', 'Strength', 0, 2, 0.8, when: _classic),
        Param('mix', 'Strength', 0, 1, 0.9, when: _ai),
        Param('grain', 'Keep grain', 0, 1, 0.15,
            help: 'A little natural grain avoids a plastic look.'),
        Param('chroma', 'Colour noise', 0, 10, 4),
        Param('layers', 'Colour layers', 1, 6, 4, decimals: 0, when: _classic),
      ],
      local: true),
  Proc(
      'deconv',
      'Sharpen (deconvolution)',
      'Deconvolution (Richardson-Lucy)',
      'Undoes atmospheric blur using the star size measured in your image. '
          'If it looks crunchy, turn it down.',
      [
        Param('fwhm', 'Star size, px (0 = measure)', 0, 8, 0, decimals: 1),
        Param('iter', 'Iterations', 1, 40, 12, decimals: 0),
        Param('damp', 'Noise damping', 0, 5, 2),
        Param('amount', 'Amount', 0, 1, 0.7),
      ],
      local: true,
      wantsLinear: true),
  Proc(
      'stretch',
      'Stretch',
      'HistogramTransformation / GHS / ArcsinhStretch',
      'Turns the linear data into a visible image for good. Until now you '
          'only saw a temporary screen stretch.',
      [
        Param.choice('mode', 'Method', ['Histogram', 'GHS', 'Arcsinh'], 0),
        Param('target', 'Background level', 0.05, 0.4, 0.18),
        Param('clip', 'Shadows clip (sigma)', 0, 6, 2.8, decimals: 1),
        Param('b', 'Local intensity', 0, 12, 4, decimals: 1, when: _m1),
        Param('hp', 'Highlight protection', 0, 1, 0.1, when: _m1),
        Param.toggle('linked', 'Link channels', true,
            help: 'On keeps calibrated colour. Off balances each channel.'),
      ],
      wantsLinear: true),
  Proc(
      'separate',
      'Separate stars',
      'StarNet / StarXTerminator step',
      'Splits the image into a starless nebula and a stars-only layer.',
      [
        Param.toggle('ai', 'AI star removal', true,
            help: 'A neural network that runs on this device.'),
        Param('size', 'Largest star radius, px', 3, 90, 10,
            decimals: 0,
            help: 'Raise it when a very bright star stays in the nebula.',
            when: _classic),
        Param('sens', 'Sensitivity', 0, 1, 0.6),
        Param('grow', 'Grow mask, px', 0, 8, 2, decimals: 0, when: _classic),
      ],
      local: true),
  Proc(
      'startune',
      'Tune stars',
      'MorphologicalTransformation + Curves',
      'Works on the stars-only layer: slightly smaller, brighter and more '
          'colourful.',
      [
        Param('shrink', 'Reduce size', 0, 1, 0.3),
        Param('bright', 'Brightness', -1, 1, 0),
        Param('sat', 'Saturation', 0, 3, 1.3),
      ],
      showsStars: true,
      local: true),
  Proc(
      'background',
      'Background extraction',
      'AutomaticBackgroundExtractor / DBE',
      'Models sky glow and gradients from samples of empty sky, then removes '
          'them. Easiest on a starless image, also fine on linear data.',
      [
        Param.choice('model', 'Model',
            ['Polynomial (ABE)', 'Thin-plate spline (DBE)'], 0),
        Param('degree', 'Degree', 1, 4, 2, decimals: 0, when: _abe),
        Param('smooth', 'Smoothing', 0, 1, 0.5, when: _dbe),
        Param('tol', 'Nebula rejection', 0.5, 6, 2,
            decimals: 1, help: 'Lower ignores more of the brighter areas.'),
        Param.choice('corr', 'Correction', ['Subtract', 'Divide'], 0),
        Param('amount', 'Amount', 0, 1, 1),
      ]),
  Proc(
      'curves',
      'Nebula curves',
      'CurvesTransformation',
      'Several small adjustments beat one large one. Apply, then adjust '
          'again.',
      [
        Param.toggle('auto', 'Auto levels', false,
            help: 'Dark sky and a well-lit nebula, whatever the exposure.'),
        Param('black', 'Black point', 0, 0.3, 0.03, decimals: 3),
        Param('q1', 'Shadows', -0.2, 0.2, -0.02),
        Param('q2', 'Midtones', -0.25, 0.25, 0.05),
        Param('q3', 'Highlights', -0.2, 0.2, 0.04),
        Param('sat', 'Saturation', 0, 3, 1.2),
        Param('sky', 'Neutral sky', 0, 1, 0,
            help: 'Removes colour blotches from the dark background only.'),
      ]),
  Proc(
      'detail',
      'Nebula detail',
      'LocalHistogramEqualization + HDRMultiscaleTransform',
      'Optional. Brings out filaments and holds back blown-out cores.',
      [
        Param('lhe', 'Local contrast', 0, 1, 0.35),
        Param('radius', 'Contrast radius, px', 8, 160, 36, decimals: 0),
        Param('hdr', 'HDR core recovery', 0, 1, 0.35),
        Param('sharp', 'Fine sharpening', 0, 2, 0.5),
        Param('protect', 'Protect background', 0, 1, 0.7),
      ]),
  Proc(
      'palette',
      'Colour palette',
      'PixelMath channel combination',
      'Maps Ha, OIII and SII to red, green and blue.',
      [
        Param.choice('palette', 'Palette', paletteNames, 0),
        Param.choice('cr', 'Red from', ['Ha', 'OIII', 'SII'], 2, when: _custom),
        Param.choice('cg', 'Green from', ['Ha', 'OIII', 'SII'], 0,
            when: _custom),
        Param.choice('cb', 'Blue from', ['Ha', 'OIII', 'SII'], 1,
            when: _custom),
        Param.toggle('fit', 'Match channel strength', true,
            help: 'LinearFit: lifts weak OIII and SII to the level of Ha.',
            when: _mapped),
        Param('oiii', 'OIII boost', 0.2, 3, 1, when: _mapped),
        Param('sii', 'SII boost', 0.2, 3, 1, when: _mapped),
        Param('scnr', 'Remove green (SCNR)', 0, 1, 0.85, when: _green),
        Param('lum', 'Keep original luminance (LSHO)', 0, 1, 0.85,
            help: 'Colours the photo without flattening its detail.',
            when: _mapped),
        Param('hue', 'Hue shift °', -60, 60, 0, decimals: 0),
        Param('sat', 'Saturation', 0, 3, 1),
      ]),
  Proc(
      'recombine',
      'Recombine stars',
      'PixelMath screen blend',
      'Puts the stars-only layer back over the nebula.',
      [
        Param('opacity', 'Star strength', 0, 1.5, 0.85),
        Param('neutral', 'Whiten stars', 0, 1, 0),
      ]),
  Proc(
      'finish',
      'Final colour and contrast',
      'CurvesTransformation + ColorSaturation',
      'Last small touches before saving.',
      [
        Param('bright', 'Brightness', -0.3, 0.3, 0),
        Param('contrast', 'Contrast', 0, 1, 0.15),
        Param('high', 'Highlights', -1, 1, 0,
            help: 'Lower to recover bright cores, raise to make them glow.'),
        Param('white', 'Whites', -1, 1, 0,
            help: 'Sets how bright the brightest parts are.'),
        Param('black', 'Blacks', -1, 1, 0,
            help: 'Lower for a darker sky, raise to show faint areas.'),
        Param('clarity', 'Clarity', 0, 1, 0.15),
        Param('glow', 'Orton glow', 0, 1, 0),
        Param('vib', 'Vibrance', 0, 1, 0.2),
        Param('reds', 'Reds', 0, 2, 1),
        Param('blues', 'Blues', 0, 2, 1),
        Param('scnr', 'Remove green (SCNR)', 0, 1, 0),
      ]),
];

// ------------------------------------------------------------ Easy mode

/// The few choices left to the user in easy mode.
const easyParams = [
  Param('bright', 'Brightness', -1, 1, 0),
  Param('contrast', 'Contrast', 0, 1, 0.4),
  Param('high', 'Highlights', -1, 1, 0),
  Param('white', 'Whites', -1, 1, 0),
  Param('black', 'Blacks', -1, 1, 0),
  Param('colour', 'Colour', 0, 2, 1),
  Param('detail', 'Detail', 0, 1, 0.4),
  Param('stars', 'Stars', 0, 1.5, 0.85),
];

Map<String, double> easyDefaults() =>
    {'palette': 0, for (final p in easyParams) p.id: p.def};

/// Steps that run without questions before the palette is chosen.
List<(String, Map<String, double>)> easyHead(Doc d) => [
      for (final id in (d.linear ? presets.first : stretchedPreset)
          .order
          .takeWhile((x) => x != 'palette'))
        (
          id,
          {
            ...procById(id).defaults(d),
            // Stacked frames nearly always have ragged, noisy edges.
            if (id == 'crop') ...{'l': 2, 'r': 2, 't': 1.5, 'b': 1.5},
            // Let very bright stars such as Alnitak be separated as well.
            if (id == 'separate')
              'size': (math.min(d.img.w, d.img.h) * 0.055).clamp(10, 90).toDouble(),
          }
        ),
      // Galaxies leave plenty of real sky, so it can be flattened closely now
      // that no stars disturb the samples. Skipped for nebulae.
      (
        'background',
        {
          ...procById('background').defaults(d),
          'model': 1,
          'smooth': 0.35,
          'tol': 1.5,
          'galaxy': 1,
        }
      ),
    ];

/// Images above this size are halved in easy mode, so a phone can cope.
const easyMaxPixels = 12e6;

/// True for galaxies, star clusters and other targets that shine in all
/// colours. Emission nebulae are far stronger in red (Ha) than in green and
/// blue. Works best on a starless image.
bool looksBroadband(Doc d) {
  final im = d.img;
  if (!im.isColor || d.narrowband) return false;
  final w = im.w, h = im.h;
  final l = im.intensity();
  final sm = [for (final p in im.p) blur(p, w, h, 3)];
  final step = math.max(1, l.length ~/ 200000) | 1;
  double low(Float32List a) {
    final s = [for (var i = 0; i < a.length; i += step) a[i].toDouble()]..sort();
    return s[s.length ~/ 5];
  }

  final s = [for (var i = 0; i < l.length; i += step) l[i].toDouble()]..sort();
  final lo = s[s.length ~/ 5], hi = s[(s.length * 0.99).floor()];
  final bg = [for (final p in im.p) low(p)];
  final r = <double>[];
  for (var i = 0; i < l.length; i += step) {
    if (l[i] <= lo + 0.25 * (hi - lo)) continue;
    final red = sm[0][i] - bg[0];
    r.add(red / math.max(1e-3, (sm[1][i] - bg[1] + sm[2][i] - bg[2]) / 2));
  }
  return r.length > 50 && medianOf(r) < 1.42;
}

/// Translates the easy choices into settings for the remaining steps.
List<(String, Map<String, double>)> easyTail(Map<String, double> v) {
  final c = v['colour']!, k = v['contrast']!, t = v['detail']!;
  // The photo's own colours are already saturated, unlike a mapped palette, so
  // Natural RGB gets a much smaller push.
  final own = v['palette'] == 9, galaxy = own && v['galaxy'] == 1;
  Map<String, double> m(String id, Map<String, double> o) =>
      {...procById(id).defaults(null), ...o};
  return [
    ('palette', m('palette', {if (galaxy) 'magenta': 1, 'palette': v['palette']!, 'sat': galaxy ? 0.3 + 1.3 * c : own ? 0.35 + 0.65 * c : 0.3 + 1.1 * c})),
    ('detail', m('detail', {'lhe': 0.9 * t, 'sharp': 1.2 * t})),
    (
      'curves',
      m('curves', {'auto': 1, 'black': 0.02, 'q2': (galaxy ? 0.07 : 0.02) + 0.15 * v['bright']!, if (galaxy) 'q1': 0.02, if (galaxy) 'sky': 0.85, 'sat': own ? 0.5 + 0.55 * c : 0.5 + 0.6 * c})
    ),
    ('recombine', m('recombine', {'opacity': v['stars']!, 'neutral': 0.35})),
    (
      'finish',
      m('finish', {
        'contrast': 0.375 * k,
        'clarity': 0.375 * k,
        if (own) 'vib': galaxy ? 0.3 : 0,
        for (final id in const ['high', 'white', 'black']) id: v[id]!,
      })
    ),
  ];
}

Future<Doc> runAll(Doc d, List<(String, Map<String, double>)> steps,
    {double scale = 1, AiModels? ai}) async {
  for (final (id, v) in steps) {
    if (id == 'recombine' && d.stars == null) continue;
    try {
      d = await runStep(id, d, v, scale: scale, ai: ai);
    } on NotNeeded {
      continue;
    }
  }
  return d;
}

Proc procById(String id) => workflow.firstWhere((p) => p.id == id);

/// Like [runProcess], but uses the neural networks where they are wanted and
/// available.
Future<Doc> runStep(String id, Doc d, Map<String, double> v,
    {double scale = 1, AiModels? ai}) async {
  if (ai != null && v['ai'] == 1) {
    if (id == 'denoise') return d.withImg(await _aiDenoise(d, v, ai));
    if (id == 'separate') return _aiSeparate(d, v['sens']!, ai);
  }
  return runProcess(id, d, v, scale: scale);
}

/// Runs one process. [scale] is preview pixels per full-size pixel, so that
/// radii mean the same thing in a reduced preview.
Doc runProcess(String id, Doc d, Map<String, double> v, {double scale = 1}) {
  double g(String k) => v[k]!;
  switch (id) {
    case 'color':
      return _color(d, g('white').round(), g('amount'));
    case 'crop':
      return _crop(d, v);
    case 'denoise':
      return d.withImg(
          _denoise(d.img, g('lum'), g('grain'), g('chroma'), g('layers').round()));
    case 'deconv':
      return d.withImg(_deconv(
          d.img, g('fwhm') * scale, g('iter').round(), g('damp'), g('amount')));
    case 'stretch':
      return d.withImg(_stretch(d.img, v), linear: false);
    case 'separate':
      return _separate(d, g('size') * scale, g('sens'), g('grow') * scale);
    case 'startune':
      final s = d.stars;
      if (s == null) throw ProcessError('Separate the stars first.');
      return d.withImg(d.img,
          stars: _tuneStars(s, g('shrink') * math.min(1, scale), g('bright'), g('sat')));
    case 'background':
      if (v['galaxy'] == 1 && !looksBroadband(d)) throw NotNeeded();
      return d.withImg(_background(d.img, v));
    case 'curves':
      return d.withImg(_curves(d.img, v));
    case 'detail':
      return d.withImg(_detail(d.img, v, scale));
    case 'palette':
      return d.asRgb(applyPalette(d, v));
    case 'recombine':
      return _recombine(d, g('opacity'), g('neutral'));
    case 'finish':
      return d.withImg(_finish(d.img, v, scale));
  }
  throw ProcessError('Unknown process $id');
}

double _smooth(double a, double b, double x) {
  final t = ((x - a) / (b - a)).clamp(0.0, 1.0);
  return t * t * (3 - 2 * t);
}

// ------------------------------------------------------------ Calibration

Doc _color(Doc d, int white, double amount) {
  final im = d.img;
  if (!im.isColor) return d;
  final w = im.w, h = im.h;
  // Median of small tiles; the darkest ones are taken as empty sky.
  final t = math.max(4, math.min(w, h) ~/ 40);
  final tiles = <List<double>>[];
  final buf = [for (var k = 0; k < 3; k++) <double>[]];
  final step = math.max(1, t ~/ 8);
  for (var y = 0; y + t <= h; y += t) {
    for (var x = 0; x + t <= w; x += t) {
      for (final b in buf) {
        b.clear();
      }
      var zero = 0;
      for (var j = 0; j < t; j += step) {
        for (var i = 0; i < t; i += step) {
          final o = (y + j) * w + x + i;
          for (var k = 0; k < 3; k++) {
            buf[k].add(im.p[k][o]);
          }
          if (im.p[0][o] <= 0 && im.p[1][o] <= 0) zero++;
        }
      }
      if (zero > buf[0].length ~/ 10) continue; // empty stacking border
      tiles.add([for (final b in buf) medianOf(b)]);
    }
  }
  if (tiles.isEmpty) return d;
  tiles.sort((a, b) => (a[0] + a[1] + a[2]).compareTo(b[0] + b[1] + b[2]));
  final n = math.max(1, tiles.length ~/ 7);
  final bg = [
    for (var k = 0; k < 3; k++) medianOf([for (final q in tiles.take(n)) q[k]])
  ];

  final gain = [1.0, 1.0, 1.0];
  if (white == 0) {
    final stars = detectStars(im.intensity(), w, h);
    if (stars.length >= 5) {
      final flux = [for (var k = 0; k < 3; k++) <double>[]];
      for (final s in stars) {
        final cx = s.x.round(), cy = s.y.round();
        final f = <double>[];
        for (var k = 0; k < 3; k++) {
          final a = im.p[k];
          final ring = <double>[];
          for (var i = 0; i < 24; i++) {
            final ang = i * math.pi / 12;
            ring.add(a[(cy + 7 * math.sin(ang)).round().clamp(0, h - 1) * w +
                (cx + 7 * math.cos(ang)).round().clamp(0, w - 1)]);
          }
          final b = medianOf(ring);
          var sum = 0.0;
          for (var j = -3; j <= 3; j++) {
            for (var i = -3; i <= 3; i++) {
              sum += a[(cy + j) * w + cx + i] - b;
            }
          }
          f.add(sum);
        }
        final tot = f[0] + f[1] + f[2];
        if (f.any((x) => x <= 0)) continue;
        for (var k = 0; k < 3; k++) {
          flux[k].add(f[k] / tot);
        }
      }
      if (flux[0].length >= 5) {
        for (var k = 0; k < 3; k++) {
          gain[k] = 1 / medianOf(flux[k]);
        }
      }
    }
  } else if (white == 1) {
    for (var k = 0; k < 3; k++) {
      final a = im.p[k];
      final lim = bg[k] + 3 * Stats.of(a).sigma;
      var s = 0.0;
      for (var i = 0; i < a.length; i++) {
        if (a[i] > lim && a[i] < 0.95) s += a[i] - bg[k];
      }
      gain[k] = s > 0 ? 1 / s : 1;
    }
  }
  // Normalise so overall brightness is unchanged, and stay within reason.
  final mean = (gain[0] + gain[1] + gain[2]) / 3;
  for (var k = 0; k < 3; k++) {
    gain[k] = 1 + amount * ((gain[k] / mean).clamp(0.2, 5.0) - 1);
  }
  final target = (bg[0] + bg[1] + bg[2]) / 3;
  final out = Img.blank(w, h, 3);
  for (var k = 0; k < 3; k++) {
    final s = im.p[k], o = out.p[k];
    final b0 = bg[k], g = gain[k], off = b0 + amount * (target - b0);
    for (var i = 0; i < o.length; i++) {
      o[i] = s[i] <= 0 ? 0 : clamp01((s[i] - b0) * g + off);
    }
  }
  return d.withImg(out);
}

Doc _crop(Doc d, Map<String, double> v) {
  Img f(Img im) {
    final x0 = (im.w * v['l']! / 100).round();
    final y0 = (im.h * v['t']! / 100).round();
    final cw = math.max(16, im.w - x0 - (im.w * v['r']! / 100).round());
    final ch = math.max(16, im.h - y0 - (im.h * v['b']! / 100).round());
    if (x0 + cw > im.w || y0 + ch > im.h) throw ProcessError('Crop is too tight.');
    return im
        .crop(x0, y0, cw, ch)
        .rotated(v['rot']!.round(), v['mirror']! > 0.5);
  }

  return d.withImg(f(d.img), stars: d.stars == null ? null : f(d.stars!));
}

// ------------------------------------------------------------ Linear stage

Img _denoise(Img im, double lum, double grain, double chroma, int layers) {
  final w = im.w, h = im.h, n = im.n;
  final y = im.intensity();
  final np = lum > 0 ? nonLocalMeans(y, im.p, w, h, lum) : im.p;
  if (!im.isColor) {
    final o = Float32List(n);
    for (var i = 0; i < n; i++) {
      o[i] = np[0][i] + grain * (y[i] - np[0][i]);
    }
    return Img(w, h, [o]);
  }
  // What averaging leaves behind is weak and blotchy; a gentle wavelet pass
  // removes it without touching real structure.
  final av = Img(w, h, np).intensity();
  final yd = lum > 0 ? starletDenoise(av, w, h, 4, 2.2 * lum, 0.5) : av;
  if (lum > 0) fillPits(yd, y, w, h);
  final dif = <Float32List>[];
  for (var k = 0; k < 2; k++) {
    final q = Float32List(n);
    for (var i = 0; i < n; i++) {
      q[i] = np[k][i] - av[i];
    }
    dif.add(chroma > 0 ? starletDenoise(q, w, h, layers, chroma, 0.4) : q);
  }
  final out = Img.blank(w, h, 3);
  for (var i = 0; i < n; i++) {
    final l = yd[i] + grain * (y[i] - yd[i]); // grain returns without colour
    final a = dif[0][i], b = dif[1][i];
    out.p[0][i] = clamp01(l + a);
    out.p[1][i] = clamp01(l + b);
    out.p[2][i] = clamp01(l - a - b); // the three differences sum to zero
  }
  return out;
}

Img _deconv(Img im, double fwhm, int iter, double damp, double amount) {
  final w = im.w, h = im.h;
  final l = im.intensity();
  final f = fwhm > 0 ? fwhm : (measureFwhm(l, w, h) ?? 2.5);
  final psf = gaussianKernel(f / 2.3548);
  final noise = _noiseSigma(l, w, h);
  var est = Float32List.fromList(l);
  for (var it = 0; it < iter; it++) {
    final c = convolve(est, w, h, psf);
    final ratio = Float32List(l.length);
    for (var i = 0; i < ratio.length; i++) {
      final cv = math.max(c[i], 1e-7), diff = l[i] - cv;
      var q = 1.0;
      if (damp > 0 && noise > 0) {
        final u = diff.abs() / (damp * noise);
        if (u < 1) q = u * u; // ignore differences that are only noise
      }
      ratio[i] = 1 + q * diff / cv;
    }
    final corr = convolve(ratio, w, h, psf);
    for (var i = 0; i < est.length; i++) {
      est[i] = est[i] * corr[i];
    }
  }
  // Never go darker than the surroundings were: this prevents dark rings.
  final floor = extremum(l, w, h, f.ceil(), max: false);
  final st = Stats.of(l);
  final guide = blur(l, w, h, 1);
  // Bright stars are saturated or undersampled, and deconvolution draws rings
  // around those. A star mask leaves them alone.
  final r = math.max(3, (2.5 * f).ceil());
  final open = extremum(extremum(l, w, h, r, max: false), w, h, r, max: true);
  final hit = Float32List(l.length);
  for (var i = 0; i < hit.length; i++) {
    if (guide[i] - open[i] > 10 * st.sigma) hit[i] = 1;
  }
  final stars = blur(
      extremum(hit, w, h, (1.6 * f).ceil(), max: true), w, h, math.max(1, 0.6 * f));
  final out = Img.blank(w, h, im.c);
  for (var i = 0; i < l.length; i++) {
    final e = math.max(est[i], floor[i]);
    final m = amount *
        (1 - clamp01(stars[i])) *
        (st.sigma > 0 ? _smooth(0.5, 3, (guide[i] - st.median) / st.sigma) : 1);
    final q = l[i] > 1e-7 ? 1 + m * (e / l[i] - 1) : 1.0;
    for (var k = 0; k < im.c; k++) {
      out.p[k][i] = clamp01(im.p[k][i] * q);
    }
  }
  return out;
}

/// Noise of the finest wavelet layer, scaled to per-pixel sigma.
double _noiseSigma(Float32List a, int w, int h) {
  final sm = starletSmooth(a, w, h, 0);
  final d = Float32List(a.length);
  for (var i = 0; i < d.length; i++) {
    d[i] = a[i] - sm[i];
  }
  return Stats.of(d).sigma / 0.89;
}

Img _stretch(Img im, Map<String, double> v) {
  final mode = v['mode']!.round();
  final target = v['target']!, clip = -v['clip']!;
  final linked = v['linked']! > 0.5;
  final out = Img.blank(im.w, im.h, im.c);
  if (mode == 0) {
    final st = Stf.forImage(im, linked: linked, clip: clip, target: target);
    for (var k = 0; k < im.c; k++) {
      final s = im.p[k], o = out.p[k], t = st[k];
      for (var i = 0; i < o.length; i++) {
        o[i] = clamp01(t.apply(s[i]));
      }
    }
    return out;
  }
  // Remove the pedestal per channel or for all channels together.
  final stats = [for (final q in im.p) Stats.of(q)];
  var c0 = [for (final s in stats) math.max(0.0, s.median + clip * s.sigma)];
  var med = [for (final s in stats) s.median];
  if (linked) {
    final a = c0.reduce((x, y) => x + y) / im.c;
    final b = med.reduce((x, y) => x + y) / im.c;
    c0 = List.filled(im.c, a);
    med = List.filled(im.c, b);
  }
  final bgs = [
    for (var k = 0; k < im.c; k++) math.max(1e-7, (med[k] - c0[k]) / (1 - c0[k]))
  ];
  if (mode == 1) {
    for (var k = 0; k < im.c; k++) {
      final f = ghsForTarget(bgs[k], target, v['b']!, 1 - v['hp']!);
      final s = im.p[k], o = out.p[k];
      for (var i = 0; i < o.length; i++) {
        o[i] = clamp01(f(clamp01((s[i] - c0[k]) / (1 - c0[k]))));
      }
    }
    return out;
  }
  // Arcsinh: one factor per pixel, so star and nebula colours survive.
  // Unlinked mode first scales the channel backgrounds to match.
  final bg = bgs.reduce((x, y) => x + y) / im.c;
  final scale = [for (final b in bgs) (bg / b).clamp(0.1, 10.0)];
  var lo = 0.0, hi = 18.0;
  double fn(double x, double s) => _asinh(x * s) / _asinh(s);
  for (var i = 0; i < 60; i++) {
    final m = (lo + hi) / 2;
    if (fn(bg, math.exp(m)) < target) {
      lo = m;
    } else {
      hi = m;
    }
  }
  final s = math.exp(hi);
  final a = Float64List(im.c);
  for (var i = 0; i < im.n; i++) {
    var y = 0.0, mx = 0.0;
    for (var k = 0; k < im.c; k++) {
      a[k] = clamp01((im.p[k][i] - c0[k]) / (1 - c0[k])) * scale[k];
      y += a[k] / im.c;
    }
    final q = y > 1e-9 ? fn(math.min(1, y), s) / y : 0.0;
    for (var k = 0; k < im.c; k++) {
      a[k] *= q;
      mx = math.max(mx, a[k]);
    }
    final n = mx > 1 ? 1 / mx : 1.0; // keep hue instead of clipping to white
    for (var k = 0; k < im.c; k++) {
      out.p[k][i] = a[k] * n;
    }
  }
  return out;
}

double _asinh(double x) => math.log(x + math.sqrt(x * x + 1));

/// Generalised hyperbolic stretch centred on [sp], with the strength solved so
/// that the background lands on [target]. Linear above [hp].
double Function(double) ghsForTarget(
    double sp, double target, double b, double hp) {
  double Function(double) make(double d) {
    double t(double u) => b < 0.01
        ? 1 - math.exp(-d * u)
        : 1 - math.pow(1 + b * d * u, -1 / b).toDouble();
    double dt(double u) => b < 0.01
        ? d * math.exp(-d * u)
        : d * math.pow(1 + b * d * u, -(1 + b) / b).toDouble();
    final h = math.max(sp + 1e-6, hp);
    final th = t(h - sp), sh = dt(h - sp);
    double f(double x) {
      if (x < sp) return -t(sp - x);
      return x <= h ? t(x - sp) : th + sh * (x - h);
    }

    final f0 = f(0), f1 = f(1);
    return (x) => (f(x) - f0) / (f1 - f0);
  }

  var lo = -8.0, hi = 25.0;
  for (var i = 0; i < 70; i++) {
    final m = (lo + hi) / 2;
    if (make(math.exp(m))(sp) < target) {
      lo = m;
    } else {
      hi = m;
    }
  }
  return make(math.exp(hi));
}

// ------------------------------------------------------------ Stars

Doc _separate(Doc d, double size, double sens, double grow) {
  if (d.linear) throw ProcessError('Stretch the image before separating stars.');
  if (d.stars != null) throw ProcessError('The stars are already separated.');
  final im = d.img, w = im.w, h = im.h, n = im.n;
  // The middle channel: stars shine in at least two channels, while pure Ha
  // or OIII knots show in only one and are left alone.
  final m = Float32List(n);
  for (var i = 0; i < n; i++) {
    if (im.isColor) {
      final a = im.p[0][i], b = im.p[1][i], c = im.p[2][i];
      m[i] = math.max(math.min(a, b), math.min(math.max(a, b), c));
    } else {
      m[i] = im.p[0][i];
    }
  }
  final sm = blur(m, w, h, 0.6);
  final noise = _noiseSigma(sm, w, h);
  final mask = Uint8List(n), bright = Uint8List(n);
  final maxR = math.max(2, size.round());
  // Small stars first, then bigger ones. Each opening only removes what is
  // narrower than its window, so nebulosity stays out of the mask.
  final psf = measureFwhm(m, w, h) ?? 2.5;
  final radii = <int>{};
  for (var r = 2.0; r < maxR; r *= 1.8) {
    radii.add(r.round());
  }
  radii.add(maxR);
  final thrBase = math.max(0.012, 5 * noise) * (1.9 - 1.6 * sens);
  for (final r in radii) {
    final op = extremum(extremum(sm, w, h, r, max: false), w, h, r, max: true);
    final hit = Uint8List(n);
    final thr = thrBase * (1 + 0.12 * r);
    for (var i = 0; i < n; i++) {
      // Higher contrast is needed on top of bright nebulosity.
      if (sm[i] - op[i] > thr * (1 + 1.5 * op[i])) hit[i] = 1;
    }
    _keepStarShapes(im, hit, bright, sm, op, w, h, r, psf);
    for (var i = 0; i < n; i++) {
      if (hit[i] != 0) mask[i] = 1;
    }
  }
  // Bright stars have wide faint wings, so their mask grows further.
  final grown = Uint8List(n);
  for (final (src, g) in [(mask, grow.round()), (bright, (grow * 2.5).round())]) {
    if (g < 1) {
      for (var i = 0; i < n; i++) {
        grown[i] |= src[i];
      }
      continue;
    }
    final f = Float32List(n);
    for (var i = 0; i < n; i++) {
      f[i] = src[i].toDouble();
    }
    final dil = blur(extremum(f, w, h, g, max: true), w, h, 0.4 * g);
    for (var i = 0; i < n; i++) {
      if (dil[i] > 0.4) {
        grown[i] = 1;

      }
    }
  }
  final rnd = math.Random(7);
  final starless = Img.blank(w, h, im.c), stars = Img.blank(w, h, im.c);
  for (var k = 0; k < im.c; k++) {
    final s = im.p[k];
    final fill = inpaint(s, grown, w, h);
    final ns = _noiseSigma(s, w, h);
    final o = starless.p[k], t = stars.p[k];
    for (var i = 0; i < n; i++) {
      if (grown[i] == 0) {
        o[i] = s[i];
        continue;
      }
      // Matching grain stops repaired spots from looking plastic.
      final u = math.sqrt(-2 * math.log(1 - rnd.nextDouble())) *
          math.cos(2 * math.pi * rnd.nextDouble());
      final b = math.min(s[i].toDouble(), clamp01(fill[i] + ns * u * 0.8));
      o[i] = b;
      // Inverse of the screen blend, so recombining restores the original.
      t[i] = b < 0.9999 ? clamp01((s[i] - b) / (1 - b)) : 0;
    }
  }
  if (im.isColor) {
    // Where one channel dominates the star layer, the surplus is nebula light
    // (usually Ha) and goes back. The screen blend stays exactly reversible.
    for (var i = 0; i < n; i++) {
      if (grown[i] == 0 || bright[i] != 0) continue;
      final a = stars.p[0][i], b = stars.p[1][i], c = stars.p[2][i];
      final mid = math.max(math.min(a, b), math.min(math.max(a, b), c));
      final cap = 1.35 * mid;
      for (var k = 0; k < 3; k++) {
        if (stars.p[k][i] <= cap) continue;
        stars.p[k][i] = cap;
        starless.p[k][i] = clamp01((im.p[k][i] - cap) / (1 - math.min(cap, 0.999)));
      }
    }
  }
  return d.withImg(starless, stars: stars);
}

/// Drops connected regions that are not compact and peaked like a star.
void _keepStarShapes(Img im,
    Uint8List hit, Uint8List bright, Float32List a, Float32List op, int w,
    int h, int r, double psf) {
  final seen = Uint8List(hit.length);
  final stack = <int>[], blob = <int>[];
  final lim = (2 * r + 3) * (2 * r + 3) * 1.3;
  for (var s = 0; s < hit.length; s++) {
    if (hit[s] == 0 || seen[s] != 0) continue;
    stack
      ..clear()
      ..add(s);
    blob.clear();
    seen[s] = 1;
    var x0 = w, x1 = 0, y0 = h, y1 = 0, peak = 0.0, sum = 0.0;
    while (stack.isNotEmpty) {
      final i = stack.removeLast();
      blob.add(i);
      final x = i % w, y = i ~/ w;
      if (x < x0) x0 = x;
      if (x > x1) x1 = x;
      if (y < y0) y0 = y;
      if (y > y1) y1 = y;
      final e = a[i] - op[i];
      sum += e;
      if (e > peak) peak = e;
      void go(int j) {
        if (hit[j] != 0 && seen[j] == 0) {
          seen[j] = 1;
          stack.add(j);
        }
      }

      if (x > 0) go(i - 1);
      if (x < w - 1) go(i + 1);
      if (y > 0) go(i - w);
      if (y < h - 1) go(i + w);
    }
    final bw = x1 - x0 + 1, bh = y1 - y0 + 1;
    final aspect = math.max(bw, bh) / math.min(bw, bh);
    final fill = blob.length / (bw * bh);
    // Mean over peak: near 1 for flat nebula patches, low for stars. Bright
    // saturated stars are flat too, so they pass on their peak alone.
    final flat = sum / blob.length / peak;
    // Faint stars are as small as the seeing allows. Only bright, saturated
    // ones may be wide; anything else that wide is nebula.
    final reach = psf * (1.6 + 5 * math.max(0, peak - 0.25));
    final wide = peak > 0.6 || blob.length <= math.pi * reach * reach;
    final ok = wide &&
        blob.length <= lim &&
        blob.length >= 2 &&
        (aspect < 2.2 || blob.length < 8) &&
        fill > 0.42 &&
        (flat < 0.72 || peak > 0.35 || blob.length < 10) &&
        _whiteEnough(im, blob, x0, x1, y0, y1,
            wide: blob.length > math.pi * math.pow(2.2 * psf, 2));
    if (!ok) {
      for (final i in blob) {
        hit[i] = 0;
      }
    } else if (peak > 0.3 &&
        _whiteEnough(im, blob, x0, x1, y0, y1, wide: true)) {
      for (final i in blob) {
        bright[i] = 1;
      }
    }
  }
}

/// Stars rise above their surroundings in every channel. A knot or ridge of
/// Ha does so almost only in red, so it belongs to the nebula.
bool _whiteEnough(Img im, List<int> blob, int x0, int x1, int y0, int y1,
    {required bool wide}) {
  if (!im.isColor) return true;
  final w = im.w, h = im.h;
  final a = math.max(0, x0 - 2), b = math.min(w - 1, x1 + 2);
  final c = math.max(0, y0 - 2), d = math.min(h - 1, y1 + 2);
  final e = <double>[];
  for (var k = 0; k < 3; k++) {
    final q = im.p[k];
    final edge = <double>[
      for (var x = a; x <= b; x++) ...[q[c * w + x], q[d * w + x]],
      for (var y = c; y <= d; y++) ...[q[y * w + a], q[y * w + b]],
    ];
    var s = 0.0;
    for (final i in blob) {
      s += q[i];
    }
    e.add(s / blob.length - medianOf(edge));
  }
  e.sort();
  // A wide star is saturated and therefore white. A pink disc is a nebula.
  if (wide) return e[2] > 0 && e[0] > 0.72 * e[2];
  return e[2] > 0 && e[1] > 0.5 * e[2] && e[0] > 0.2 * e[2];
}

Img _tuneStars(Img s, double shrink, double bright, double sat) {
  final w = s.w, h = s.h;
  final l = s.luminance();
  final small = shrink > 0 ? extremum(l, w, h, 1, max: false) : l;
  final mid = (0.5 - 0.35 * bright).clamp(0.05, 0.95).toDouble();
  final out = Img.blank(w, h, s.c);
  for (var i = 0; i < l.length; i++) {
    if (l[i] <= 0) continue;
    final t = l[i] + shrink * (small[i] - l[i]);
    final q = mtf(mid, clamp01(t)) / l[i], y = l[i] * q;
    for (var k = 0; k < s.c; k++) {
      out.p[k][i] = clamp01(y + (s.p[k][i] * q - y) * sat);
    }
  }
  return out;
}

Doc _recombine(Doc d, double opacity, double neutral) {
  final s = d.stars;
  if (s == null) throw ProcessError('There is no stars-only layer to add back.');
  final im = d.img;
  final l = s.luminance();
  final out = Img.blank(im.w, im.h, im.c);
  for (var k = 0; k < im.c; k++) {
    final a = im.p[k], b = s.p[math.min(k, s.c - 1)], o = out.p[k];
    for (var i = 0; i < o.length; i++) {
      final t = clamp01((b[i] + (l[i] - b[i]) * neutral) * opacity);
      o[i] = 1 - (1 - a[i]) * (1 - t);
    }
  }
  return d.withImg(out, dropStars: true);
}

// ------------------------------------------------------------ Background

Img _background(Img im, Map<String, double> v) {
  final w = im.w, h = im.h;
  final tps = v['model'] == 1;
  final tol = v['tol']!, amount = v['amount']!, divide = v['corr'] == 1;
  final deg = v['degree']!.round();
  final across = tps ? 14 : 22;
  final cell = math.max(w, h) / across;
  final nx = math.max(3, (w / cell).round()), ny = math.max(3, (h / cell).round());
  final box = math.max(2, (cell * 0.3).round());
  final st = math.max(1, box ~/ 12);
  final lum = im.intensity();

  // One median per sample box, for the intensity and every channel.
  final sx = <double>[], sy = <double>[], sl = <double>[];
  final sc = [for (var k = 0; k < im.c; k++) <double>[]];
  for (var j = 0; j < ny; j++) {
    for (var i = 0; i < nx; i++) {
      final cx = ((i + 0.5) * w / nx).round(), cy = ((j + 0.5) * h / ny).round();
      final a = <double>[];
      final cs = [for (var k = 0; k < im.c; k++) <double>[]];
      for (var y = math.max(0, cy - box); y <= math.min(h - 1, cy + box); y += st) {
        for (var x = math.max(0, cx - box); x <= math.min(w - 1, cx + box); x += st) {
          final o = y * w + x;
          if (lum[o] <= 0) continue;
          a.add(lum[o]);
          for (var k = 0; k < im.c; k++) {
            cs[k].add(im.p[k][o]);
          }
        }
      }
      if (a.length < 9) continue;
      sx.add(2 * cx / w - 1);
      sy.add(2 * cy / h - 1);
      sl.add(medianOf(a));
      for (var k = 0; k < im.c; k++) {
        sc[k].add(medianOf(cs[k]));
      }
    }
  }
  if (sx.length < 12) throw ProcessError('Not enough sky to sample.');

  List<double> terms(double x, double y, int dg) {
    final t = <double>[];
    for (var a = 0; a <= dg; a++) {
      for (var b = 0; a + b <= dg; b++) {
        t.add((math.pow(x, a) * math.pow(y, b)).toDouble());
      }
    }
    return t;
  }

  Float64List fit(List<double> z, List<bool> use, int dg) {
    final n = terms(0, 0, dg).length;
    final m = List.generate(n, (_) => Float64List(n));
    final b = Float64List(n);
    for (var i = 0; i < z.length; i++) {
      if (!use[i]) continue;
      final t = terms(sx[i], sy[i], dg);
      for (var p = 0; p < n; p++) {
        b[p] += t[p] * z[i];
        for (var q = 0; q < n; q++) {
          m[p][q] += t[p] * t[q];
        }
      }
    }
    for (var p = 0; p < n; p++) {
      m[p][p] += 1e-6;
    }
    return solve(m, b);
  }

  double eval(Float64List c, double x, double y, int dg) {
    final t = terms(x, y, dg);
    var s = 0.0;
    for (var i = 0; i < t.length; i++) {
      s += c[i] * t[i];
    }
    return s;
  }

  // Reject samples that sit above the surface: those contain nebulosity.
  // Low-order fits only, so the surface cannot climb onto the nebula.
  var use = List.filled(sx.length, true);
  for (var it = 0; it < 12; it++) {
    final dg = it < 4 ? 1 : math.min(2, tps ? 2 : deg);
    final c = fit(sl, use, dg);
    final res = [
      for (var i = 0; i < sl.length; i++) sl[i] - eval(c, sx[i], sy[i], dg)
    ];
    final kept = [
      for (var i = 0; i < res.length; i++)
        if (use[i]) res[i]
    ];
    final med = medianOf(kept);
    // Spread of the lower half only, which nebulosity cannot inflate.
    final low = [
      for (final r in kept)
        if (r <= med) med - r
    ];
    final sig = math.max(1e-7, 1.4826 * medianOf(low));
    // Lens and sensor errors gather in the corners, so those samples count
    // even when they are brighter than the rest.
    double lim(int i) => v['galaxy'] == 1 && sx[i] * sx[i] + sy[i] * sy[i] > 1.35
        ? 6 * tol
        : tol;
    final next = [
      for (var i = 0; i < res.length; i++)
        res[i] - med < lim(i) * sig && med - res[i] < 20 * sig
    ];
    if (next.where((x) => x).length < math.max(10, sx.length ~/ 6)) break;
    use = next;
  }

  // Evaluate on a coarse grid, then enlarge: the model is smooth anyway.
  const gw = 96;
  final gh = math.max(8, (gw * h / w).round());
  final out = Img.blank(w, h, im.c);
  final idx = [
    for (var i = 0; i < use.length; i++)
      if (use[i]) i
  ];
  final models = <Float32List>[], refs = <double>[];
  for (var k = 0; k < im.c; k++) {
    final grid = Float32List(gw * gh);
    double Function(double, double) f;
    if (tps) {
      f = _thinPlate([for (final i in idx) sx[i]], [for (final i in idx) sy[i]],
          [for (final i in idx) sc[k][i]], math.pow(10, -4 + 4 * v['smooth']!).toDouble());
    } else {
      final c = fit(sc[k], use, deg);
      f = (x, y) => eval(c, x, y, deg);
    }
    for (var y = 0; y < gh; y++) {
      for (var x = 0; x < gw; x++) {
        grid[y * gw + x] = f(2 * (x + 0.5) / gw - 1, 2 * (y + 0.5) / gh - 1);
      }
    }
    final model = resizeBilinear(grid, gw, gh, w, h);
    models.add(model);
    refs.add(Stats.of(model).median);
  }
  // Real sky between the stars is grey, so give all channels the same level.
  if (v['galaxy'] == 1) {
    refs.fillRange(0, refs.length, refs.reduce((a, b) => a + b) / refs.length);
  }
  for (var k = 0; k < im.c; k++) {
    final model = models[k], ref = refs[k];
    final s = im.p[k], o = out.p[k];
    for (var i = 0; i < o.length; i++) {
      if (s[i] <= 0) continue;
      final c = divide
          ? s[i] / math.max(model[i], ref * 0.05 + 1e-9) * ref
          : s[i] - model[i] + ref;
      o[i] = clamp01(s[i] + amount * (c - s[i]));
    }
  }
  return out;
}

/// Smoothing thin-plate spline through scattered samples.
double Function(double, double) _thinPlate(
    List<double> x, List<double> y, List<double> z, double lambda) {
  double u(double r2) => r2 < 1e-12 ? 0 : 0.5 * r2 * math.log(r2);
  final n = x.length, m = n + 3;
  final a = List.generate(m, (_) => Float64List(m));
  final b = Float64List(m);
  for (var i = 0; i < n; i++) {
    for (var j = 0; j < n; j++) {
      final dx = x[i] - x[j], dy = y[i] - y[j];
      a[i][j] = u(dx * dx + dy * dy);
    }
    a[i][i] += lambda * n * 0.05;
    a[i][n] = a[n][i] = 1;
    a[i][n + 1] = a[n + 1][i] = x[i];
    a[i][n + 2] = a[n + 2][i] = y[i];
    b[i] = z[i];
  }
  final c = solve(a, b);
  return (px, py) {
    var s = c[n] + c[n + 1] * px + c[n + 2] * py;
    for (var i = 0; i < n; i++) {
      final dx = px - x[i], dy = py - y[i];
      s += c[i] * u(dx * dx + dy * dy);
    }
    return s;
  };
}

// ------------------------------------------------------------ Neural networks

/// The network was trained on stretched images, so linear data is stretched for
/// it and brought back afterwards. Only the change it makes is applied.
Future<Img> _aiDenoise(Doc d, Map<String, double> v, AiModels ai) async {
  final im = d.img, w = im.w, h = im.h, n = im.n;
  final lo = <double>[], mid = <double>[];
  final planes = <Float32List>[];
  for (final q in im.toRgb().p) {
    if (!d.linear) {
      lo.add(0);
      mid.add(0.5);
      planes.add(q);
      continue;
    }
    final s = Stats.of(q);
    final c = (s.median - 6 * s.sigma).clamp(0.0, 0.9).toDouble();
    final x = (s.median - c) / (1 - c);
    final m = x > 0 ? mtf(0.2, x).clamp(1e-5, 0.5).toDouble() : 0.5;
    lo.add(c);
    mid.add(m);
    planes.add(Float32List.fromList(
        [for (var i = 0; i < n; i++) clamp01(mtf(m, (q[i] - c) / (1 - c)))]));
  }
  var noise = 0.0;
  for (final p in planes) {
    final sm = starletSmooth(p, w, h, 0);
    final t = Float32List(n);
    for (var i = 0; i < n; i++) {
      t[i] = p[i] - sm[i];
    }
    noise += Stats.of(t).sigma / 3;
  }
  final net = await applyNetwork(ai.denoise, planes, w, h, cond: 20 * noise);
  final mix = v['mix']!, grain = v['grain']!;
  // Slow colour blotches are wider than the network can judge. They are removed
  // the classic way, together with a trace of brightness mottling.
  final chroma = v['chroma']!;
  if (chroma > 0) {
    final y = Img(w, h, net).intensity();
    final yd = starletDenoise(y, w, h, 5, 1.8, 0.5);
    final a = Float32List(n), b = Float32List(n);
    for (var i = 0; i < n; i++) {
      a[i] = net[0][i] - y[i];
      b[i] = net[1][i] - y[i];
    }
    final ad = starletDenoise(a, w, h, 6, chroma, 0.2);
    final bd = starletDenoise(b, w, h, 6, chroma, 0.2);
    for (var i = 0; i < n; i++) {
      net[0][i] = clamp01(yd[i] + ad[i]);
      net[1][i] = clamp01(yd[i] + bd[i]);
      net[2][i] = clamp01(yd[i] - ad[i] - bd[i]);
    }
  }
  final out = Img.blank(w, h, im.c);
  for (var i = 0; i < n; i++) {
    final g = grain *
        (planes[0][i] - net[0][i] + planes[1][i] - net[1][i] + planes[2][i] - net[2][i]) /
        3; // grain returns without colour
    for (var k = 0; k < im.c; k++) {
      final a = planes[k][i];
      final b = clamp01(a + mix * (net[k][i] + g - a));
      if (!d.linear) {
        out.p[k][i] = b;
      } else {
        double back(double y) => lo[k] + (1 - lo[k]) * mtf(1 - mid[k], y);
        out.p[k][i] = clamp01(im.p[k][i] + back(b) - back(a));
      }
    }
  }
  return out;
}

/// Very bright stars are wider than the network can see at full size. They are
/// removed on a reduced copy first, where they look like ordinary stars.
Future<Img> _removeGiants(Img im, AiModels ai) async {
  const f = 5;
  final w = im.w, h = im.h;
  if (math.min(w, h) < 40 * f) return im;
  final low = Float32List(im.n);
  for (var i = 0; i < low.length; i++) {
    low[i] = math.min(im.p[0][i], math.min(im.p[1][i], im.p[2][i]));
  }
  // Large, solid, white: the core of a giant star, or of a bright nebula.
  final core = extremum(low, w, h, 6, max: false);
  final seeds = Img(w, h, [core]).bin(f);
  if (!seeds.p[0].any((v) => v > 0.8)) return im;
  final small = im.bin(f), sw = small.w, sh = small.h;
  final net = await applyNetwork(ai.stars, small.p, sw, sh);
  final diff = Float32List(small.n), hit = Float32List(small.n);
  for (var i = 0; i < small.n; i++) {
    var e = 0.0;
    for (var k = 0; k < 3; k++) {
      e = math.max(e, small.p[k][i] - net[k][i]);
    }
    diff[i] = e;
  }
  // Follow each white area. The network must recognise nearly all of it as a
  // star; a nebula core such as Orion's is only partly affected and stays.
  final seen = Uint8List(small.n);
  final low2 = small.intensity();
  var any = false;
  for (var i = 0; i < small.n; i++) {
    if (seen[i] != 0 || seeds.p[0][i] <= 0.6) continue;
    final area = <int>[i];
    seen[i] = 1;
    var gone = 0;
    for (var q = 0; q < area.length; q++) {
      final j = area[q], x = j % sw;
      if (diff[j] > 0.35) gone++;
      for (final (o, ok) in [
        (j - 1, x > 0),
        (j + 1, x < sw - 1),
        (j - sw, j >= sw),
        (j + sw, j < small.n - sw)
      ]) {
        if (ok && seen[o] == 0 && low2[o] > 0.8) {
          seen[o] = 1;
          area.add(o);
        }
      }
    }
    if (gone < 0.8 * area.length) continue;
    // Starlight falls off quickly. A nebula core sits in a bright surround.
    var cx = 0.0, cy = 0.0;
    for (final j in area) {
      cx += j % sw / area.length;
      cy += (j ~/ sw) / area.length;
    }
    final rad = 2.2 * math.sqrt(area.length / math.pi) + 2;
    final ring = <double>[];
    for (var a = 0; a < 32; a++) {
      final x = (cx + rad * math.cos(a * math.pi / 16)).round();
      final y = (cy + rad * math.sin(a * math.pi / 16)).round();
      if (x >= 0 && y >= 0 && x < sw && y < sh) ring.add(low2[y * sw + x]);
    }
    ring.sort();
    if (ring.isEmpty || ring[(ring.length * 0.7).floor()] > 0.45) continue;
    any = true;
    for (final j in area) {
      hit[j] = 1;
    }
  }
  if (!any) return im;
  final reach = extremum(hit, sw, sh, 14, max: true);
  final wide = blur(extremum(diff, sw, sh, 1, max: true), sw, sh, 1);
  final m = blur(reach, sw, sh, 2);
  for (var i = 0; i < m.length; i++) {
    m[i] *= _smooth(0.004, 0.02, wide[i]);
  }
  // Enlarging must line up with the pixels that were averaged.
  Float32List up(Float32List a) {
    final t = resizeBilinear(a, sw, sh, sw * f, sh * f);
    if (sw * f == w && sh * f == h) return t;
    final o = Float32List(im.n);
    for (var y = 0; y < h; y++) {
      final sy = math.min(y, sh * f - 1) * sw * f;
      for (var x = 0; x < w; x++) {
        o[y * w + x] = t[sy + math.min(x, sw * f - 1)];
      }
    }
    return o;
  }

  final mask = up(m);
  final out = Img.blank(w, h, 3);
  for (var k = 0; k < 3; k++) {
    final fill = up(net[k]), s = im.p[k], o = out.p[k];
    for (var i = 0; i < o.length; i++) {
      o[i] = s[i] + mask[i] * (math.min(s[i], clamp01(fill[i])) - s[i]);
    }
  }
  return out;
}

Future<Doc> _aiSeparate(Doc d, double sens, AiModels ai) async {
  if (d.linear) throw ProcessError('Stretch the image before separating stars.');
  if (d.stars != null) throw ProcessError('The stars are already separated.');
  final im = d.img.toRgb(), w = im.w, h = im.h, n = im.n;
  final first = await _removeGiants(im, ai);
  final net = await applyNetwork(ai.stars, first.p, w, h);
  // Leave everything alone where the network sees no star, so the nebula
  // keeps every bit of its original texture.
  final hit = Float32List(n);
  for (var i = 0; i < n; i++) {
    hit[i] = math.max(im.p[0][i] - net[0][i],
        math.max(im.p[1][i] - net[1][i], im.p[2][i] - net[2][i]));
  }
  final noise = _noiseSigma(im.intensity(), w, h);
  final near = blur(extremum(blur(hit, w, h, 0.7), w, h, 2, max: true), w, h, 1);
  // Under bright stars the network can only guess, which leaves small scars.
  final deep = blur(extremum(hit, w, h, 3, max: true), w, h, 1.5);
  final soft = [for (final p in net) blur(p, w, h, 2.5)];
  final t = (0.012 + 2.5 * noise) * (1.9 - 1.6 * sens);
  final starless = Img.blank(w, h, 3), stars = Img.blank(w, h, 3);
  for (var i = 0; i < n; i++) {
    final m = _smooth(0.4 * t, t, near[i]);
    for (var k = 0; k < 3; k++) {
      final s = im.p[k][i];
      final u = _smooth(0.12, 0.35, deep[i]);
      final fill = net[k][i] + u * (soft[k][i] - net[k][i]);
      final b = clamp01(s + m * (math.min(s, fill) - s));
      starless.p[k][i] = b;
      stars.p[k][i] = b < 0.9999 ? clamp01((s - b) / (1 - b)) : 0;
    }
  }
  return d.withImg(starless, stars: stars);
}

// ------------------------------------------------------------ Tone and detail

/// Monotone cubic through (0,0), three handles and (1,1), as a lookup table.
Float32List curveLut(double q1, double q2, double q3, {double black = 0}) {
  final xs = [0.0, 0.25, 0.5, 0.75, 1.0];
  final ys = [0.0, 0.25 + q1, 0.5 + q2, 0.75 + q3, 1.0];
  for (var i = 1; i < 5; i++) {
    ys[i] = math.min(1, math.max(ys[i], ys[i - 1] + 0.005));
  }
  final d = [for (var i = 0; i < 4; i++) (ys[i + 1] - ys[i]) / 0.25];
  final m = [
    d[0],
    for (var i = 1; i < 4; i++) 2 * d[i - 1] * d[i] / (d[i - 1] + d[i] + 1e-12),
    d[3]
  ];
  final lut = Float32List(4097);
  for (var i = 0; i <= 4096; i++) {
    final x = clamp01((i / 4096 - black) / (1 - black));
    final s = math.min(3, (x * 4).floor());
    final t = (x - xs[s]) * 4, t2 = t * t, t3 = t2 * t;
    lut[i] = clamp01((2 * t3 - 3 * t2 + 1) * ys[s] +
        (t3 - 2 * t2 + t) * 0.25 * m[s] +
        (-2 * t3 + 3 * t2) * ys[s + 1] +
        (t3 - t2) * 0.25 * m[s + 1]);
  }
  return lut;
}

double _look(Float32List lut, double v) {
  final x = clamp01(v) * 4096, i = x.floor();
  return i >= 4096 ? lut[4096] : lut[i] + (lut[i + 1] - lut[i]) * (x - i);
}

/// Fades colour out where the smoothed image is no brighter than empty sky.
Img _neutralSky(Img im, double amount) {
  if (!im.isColor) return im;
  final w = im.w, h = im.h, n = im.n;
  final l = im.intensity();
  final sm = blur(l, w, h, math.max(2, math.min(w, h) / 220));
  final step = math.max(1, n ~/ 100000) | 1;
  final s = [for (var i = 0; i < n; i += step) sm[i].toDouble()]..sort();
  final sky = s[(s.length * 0.3).floor()], spread = sky - s[(s.length * 0.05).floor()];
  final from = sky + spread, to = sky + 3 * spread + 0.04;
  final out = Img.blank(w, h, 3);
  for (var i = 0; i < n; i++) {
    final k = 1 - amount * (1 - _smooth(from, to, sm[i]));
    for (var c = 0; c < 3; c++) {
      out.p[c][i] = clamp01(l[i] + (im.p[c][i] - l[i]) * k);
    }
  }
  return out;
}

/// Brings the sky to a dark grey and the bright nebula parts to a clear
/// midtone, using one transfer curve for all channels.
Img _autoLevels(Img im) {
  final l = im.intensity();
  final step = math.max(1, l.length ~/ 100000) | 1;
  final s = [for (var i = 0; i < l.length; i += step) l[i].toDouble()]..sort();
  final lo = s[(s.length * 0.08).floor()], hi = s[(s.length * 0.985).floor()];
  final cut = math.max(0.0, lo - 0.055);
  final x = ((hi - cut) / (1 - cut)).clamp(1e-3, 0.999).toDouble();
  // Only brighten, and only so far that noise stays hidden.
  final m = x < 0.55 ? math.max(0.33, mtf(0.55, x)) : 0.5;
  final out = Img.blank(im.w, im.h, im.c);
  final q = Float32List(l.length);
  for (var i = 0; i < l.length; i++) {
    final u = clamp01((l[i] - cut) / (1 - cut));
    q[i] = l[i] > 1e-5 ? mtf(m, u) / l[i] : 0;
  }
  for (var k = 0; k < im.c; k++) {
    for (var i = 0; i < l.length; i++) {
      out.p[k][i] = clamp01(im.p[k][i] * q[i]);
    }
  }
  return out;
}

Img _curves(Img im, Map<String, double> v) {
  if (v['sky']! > 0) im = _neutralSky(im, v['sky']!);
  if (v['auto']! > 0.5) im = _autoLevels(im);
  final lut = curveLut(v['q1']!, v['q2']!, v['q3']!, black: v['black']!);
  final out = Img.blank(im.w, im.h, im.c);
  for (var k = 0; k < im.c; k++) {
    final s = im.p[k], o = out.p[k];
    for (var i = 0; i < o.length; i++) {
      o[i] = _look(lut, s[i]);
    }
  }
  _saturate(out, v['sat']!);
  return out;
}

/// Changes saturation in place, easing off in the dark sky background.
void _saturate(Img im, double sat) {
  if (!im.isColor || sat == 1) return;
  final r = im.p[0], g = im.p[1], b = im.p[2];
  for (var i = 0; i < im.n; i++) {
    final y = 0.2126 * r[i] + 0.7152 * g[i] + 0.0722 * b[i];
    final s = sat > 1 ? 1 + (sat - 1) * _smooth(0.05, 0.25, y) : sat;
    r[i] = clamp01(y + (r[i] - y) * s);
    g[i] = clamp01(y + (g[i] - y) * s);
    b[i] = clamp01(y + (b[i] - y) * s);
  }
}

/// Multiplies the channels so that luminance goes from [from] to [to].
Img _relight(Img im, Float32List from, Float32List to) {
  final out = Img.blank(im.w, im.h, im.c);
  for (var i = 0; i < from.length; i++) {
    final q = from[i] > 1e-5 ? math.max(0.0, to[i]) / from[i] : 1.0;
    for (var k = 0; k < im.c; k++) {
      out.p[k][i] = clamp01(im.p[k][i] * q);
    }
  }
  return out;
}

Img _detail(Img im, Map<String, double> v, double scale) {
  final w = im.w, h = im.h, n = im.n;
  final l = im.isColor ? im.intensity() : im.p[0];
  final t = Float32List.fromList(l);
  final st = Stats.of(l);
  final hdr = v['hdr']!, lhe = v['lhe']!, sharp = v['sharp']!, p = v['protect']!;
  final rad = math.max(2, (v['radius']! * scale).round());
  // Two edge-aware bases: large structures and small ones.
  final base = guidedSmooth(l, w, h, rad, 0.08);
  final mid = guidedSmooth(l, w, h, math.max(1, rad ~/ 4), 0.04);
  final fine = blur(l, w, h, math.max(0.6, 1.1 * scale));
  final guide = blur(l, w, h, math.max(1, 3 * scale));
  final piv = math.min(0.7, st.median + 0.25);
  double soft(double d, double lim) => d / (1 + d.abs() / lim);
  for (var i = 0; i < n; i++) {
    final m = 1 - p * (1 - _smooth(st.median, st.median + 0.12, guide[i]));
    final b = base[i];
    // Compress only the smooth brightness; the detail rides on top.
    final c = b > piv ? piv + (b - piv) / (1 + 1.6 * hdr * (b - piv) / (1 - piv)) : b;
    final gain = 1 + (b > piv ? hdr : 0);
    // Soft limits stop strong edges from turning into dark or bright rims.
    final d = soft(mid[i] - b, 0.10) * lhe * 1.6 +
        soft(l[i] - mid[i], 0.06) * lhe * 1.2 +
        soft(l[i] - fine[i], 0.04) * sharp * 1.5;
    t[i] = clamp01(c + (l[i] - b) * gain + m * d);
  }
  return _relight(im, l, t);
}

/// Highlights, whites and blacks, each from -1 to 1 with 0 as no change.
Img _tone(Img im, double high, double white, double black, double scale) {
  if (high == 0 && white == 0 && black == 0) return im;
  final w = im.w, h = im.h;
  var res = im;
  if (high != 0) {
    // Works on the smooth brightness, so texture inside a bright core survives
    // while the core itself gets darker or brighter.
    final l = im.isColor ? im.intensity() : im.p[0];
    final base = guidedSmooth(l, w, h, math.max(2, (24 * scale).round()), 0.1);
    final t = Float32List(l.length);
    for (var i = 0; i < t.length; i++) {
      final b = clamp01(base[i]), m = _smooth(0.3, 0.9, b);
      final to = high < 0 ? b * (1 + 0.45 * high * m) : b + 0.5 * high * m * (1 - b);
      t[i] = clamp01(to + (l[i] - b) * (high < 0 ? 1 - 0.4 * high * m : 1));
    }
    res = _relight(im, l, t);
  }
  // Levels: where pure black and pure white are placed.
  final cut = black < 0 ? -0.12 * black : 0.0, lift = black > 0 ? 0.10 * black : 0.0;
  final top = white > 0 ? 1 / (1 - 0.35 * white) : 1 + 0.3 * white;
  final lut = Float32List(4097);
  for (var i = 0; i <= 4096; i++) {
    var x = math.max(0.0, (i / 4096 - cut) / (1 - cut)) * top;
    // Rolls off softly near white instead of clipping star cores flat.
    if (top > 1 && x > 0.8) x = 0.8 + 0.2 * (1 - math.exp(-(x - 0.8) / 0.2));
    lut[i] = clamp01(x + lift * math.pow(math.max(0, 1 - x), 4));
  }
  final out = Img.blank(w, h, im.c);
  for (var k = 0; k < im.c; k++) {
    final a = res.p[k], o = out.p[k];
    for (var i = 0; i < o.length; i++) {
      o[i] = _look(lut, a[i]);
    }
  }
  return out;
}

Img _finish(Img im, Map<String, double> v, double scale) {
  final w = im.w, h = im.h;
  final c = v['contrast']!, b = v['bright']!;
  final lut = curveLut(b * 0.6 - 0.1 * c, b, b * 0.6 + 0.1 * c);
  final out = Img.blank(w, h, im.c);
  for (var k = 0; k < im.c; k++) {
    for (var i = 0; i < im.n; i++) {
      out.p[k][i] = _look(lut, im.p[k][i]);
    }
  }
  var res = out;
  final cl = v['clarity']!;
  if (cl > 0) {
    final l = out.isColor ? out.luminance() : out.p[0];
    final bl = blur(l, w, h, math.max(2, 25 * scale));
    final t = Float32List(l.length);
    for (var i = 0; i < t.length; i++) {
      // Midtones only, so black sky and star cores stay put.
      final m = 4 * l[i] * (1 - l[i]);
      t[i] = clamp01(l[i] + cl * m * (l[i] - bl[i]));
    }
    res = _relight(out, l, t);
  }
  final gl = v['glow']!;
  if (gl > 0) {
    for (var k = 0; k < res.c; k++) {
      final a = res.p[k], soft = blur(a, w, h, math.max(1.5, 18 * scale));
      for (var i = 0; i < a.length; i++) {
        // Soft light of the image with its own blur.
        final x = a[i], y = soft[i];
        a[i] = clamp01(x + gl * ((1 - 2 * y) * x * x + 2 * y * x - x));
      }
    }
  }
  res = _tone(res, v['high']!, v['white']!, v['black']!, scale);
  if (!res.isColor) return res;
  final r = res.p[0], g = res.p[1], u = res.p[2];
  final vib = v['vib']!, reds = v['reds']!, blues = v['blues']!, sc = v['scnr']!;
  for (var i = 0; i < res.n; i++) {
    var rr = r[i], gg = g[i], bb = u[i];
    final lim = (rr + bb) / 2;
    if (gg > lim) gg += sc * (lim - gg);
    final mx = math.max(rr, math.max(gg, bb)), mn = math.min(rr, math.min(gg, bb));
    final y = 0.2126 * rr + 0.7152 * gg + 0.0722 * bb;
    final sat = mx > 0 ? (mx - mn) / mx : 0.0;
    var s = 1 + vib * (1 - sat) * _smooth(0.05, 0.25, y) * 1.5;
    if (mx > mn) {
      final wr = rr == mx ? (rr - math.max(gg, bb)) / (mx - mn) : 0.0;
      final wb = bb == mx ? (bb - math.max(rr, gg)) / (mx - mn) : 0.0;
      s *= 1 + (reds - 1) * wr + (blues - 1) * wb;
    }
    r[i] = clamp01(y + (rr - y) * s);
    g[i] = clamp01(y + (gg - y) * s);
    u[i] = clamp01(y + (bb - y) * s);
  }
  return res;
}

// ------------------------------------------------------------ Palette

/// Splits the document into Ha, OIII and SII. A one-shot-colour image taken
/// through a dual-band filter has Ha in red and OIII in green and blue. SII
/// lies in the same red pixels as Ha, so for those it can only be imitated.
List<Float32List> narrowbandChannels(Doc d, {bool fit = true}) {
  final im = d.img.toRgb();
  final n = im.n;
  final ha = im.p[0];
  Float32List o3, s2;
  if (d.narrowband) {
    o3 = im.p[1];
    s2 = im.p[2];
  } else {
    o3 = Float32List(n);
    for (var i = 0; i < n; i++) {
      o3[i] = (im.p[1][i] + im.p[2][i]) / 2;
    }
    s2 = ha;
  }
  final sh = _span(ha);
  if (fit) o3 = _fitTo(o3, sh);
  final real = d.narrowband && d.realSii;
  if (real) {
    if (fit) s2 = _fitTo(s2, sh);
  } else {
    final bg = _span(o3)[0];
    final s = Float32List(n);
    for (var i = 0; i < n; i++) {
      // SII tends to follow Ha but to be weak where OIII is strong.
      final o = math.max(0.0, o3[i] - bg);
      s[i] = clamp01(sh[0] + (ha[i] - sh[0]) * (0.95 - 0.5 * math.min(1, o * 1.5)));
    }
    s2 = s;
  }
  return [ha, o3, s2];
}

/// Background level and signal height above it.
List<double> _span(Float32List a) {
  final step = math.max(1, a.length ~/ 100000) | 1;
  final s = [for (var i = 0; i < a.length; i += step) a[i].toDouble()]..sort();
  final lo = s[s.length ~/ 5];
  return [lo, math.max(1e-4, s[(s.length * 0.99).floor()] - lo)];
}

Float32List _fitTo(Float32List a, List<double> ref) {
  final s = _span(a);
  // Weak channels are lifted, but a channel with hardly any signal is mostly
  // starlight and noise. Lifting that fully would invent a gas that isn't there.
  final most = (0.6 + 16 * s[1]).clamp(1.4, 3.0);
  final g = (ref[1] / s[1]).clamp(0.25, most);
  final out = Float32List(a.length);
  for (var i = 0; i < a.length; i++) {
    out[i] = clamp01(ref[0] + (a[i] - s[0]) * g);
  }
  return out;
}

Img applyPalette(Doc d, Map<String, double> v) {
  final pal = v['palette']!.round();
  final n = d.img.n;
  final out = Img.blank(d.img.w, d.img.h, 3);
  final r = out.p[0], g = out.p[1], b = out.p[2];
  if (pal == 9) {
    final s = d.img.toRgb();
    for (var k = 0; k < 3; k++) {
      out.p[k].setAll(0, s.p[k]);
    }
  } else {
    final ch = narrowbandChannels(d, fit: v['fit']! > 0.5);
    final ha = ch[0];
    final o3 = _boost(ch[1], v['oiii']!), s2 = _boost(ch[2], v['sii']!);
    final src = [ha, o3, s2];
    const h = 0, o = 1, s = 2;
    const maps = {
      0: [s, h, o],
      2: [h, o, o],
      4: [h, s, o],
      5: [h, o, s],
      6: [o, h, s],
      7: [o, s, h],
      8: [s, o, h],
    };
    if (pal == 1 || pal == 3) {
      // Dynamic combination: the mix varies with the signal in each pixel.
      for (var i = 0; i < n; i++) {
        final hh = ha[i], oo = o3[i], oh = oo * hh;
        final t = math.pow(oh, 1 - oh).toDouble();
        if (pal == 1) {
          final q = math.pow(oo, 1 - oo).toDouble();
          r[i] = q * s2[i] + (1 - q) * hh;
        } else {
          r[i] = hh;
        }
        g[i] = t * hh + (1 - t) * oo;
        b[i] = oo;
      }
    } else {
      final m = maps[pal] ??
          [v['cr']!.round(), v['cg']!.round(), v['cb']!.round()];
      for (var k = 0; k < 3; k++) {
        out.p[k].setAll(0, src[m[k]]);
      }
    }
  }
  if (_green(v)) {
    final a = v['scnr']!;
    for (var i = 0; i < n; i++) {
      final lim = (r[i] + b[i]) / 2; // SCNR, average neutral
      if (g[i] > lim) g[i] += a * (lim - g[i]);
    }
  }
  final hue = v['hue']! * math.pi / 180;
  if (hue != 0) {
    // Rotation around the grey axis.
    final c = math.cos(hue), t = (1 - c) / 3, q = math.sqrt(1 / 3) * math.sin(hue);
    for (var i = 0; i < n; i++) {
      final x = r[i], y = g[i], z = b[i];
      r[i] = clamp01((c + t) * x + (t - q) * y + (t + q) * z);
      g[i] = clamp01((t + q) * x + (c + t) * y + (t - q) * z);
      b[i] = clamp01((t - q) * x + (t + q) * y + (c + t) * z);
    }
  }
  if (v['magenta'] == 1) {
    // Starlight runs from orange through white to blue, always with green about
    // midway between red and blue. Less green than that is a colour cast.
    for (var i = 0; i < n; i++) {
      final lim = (r[i] + b[i]) / 2;
      if (g[i] < lim) g[i] += 0.9 * (lim - g[i]);
    }
  }
  _saturate(out, v['sat']!);
  if (pal != 9) _keepLuminance(d, out, v['lum']!);
  return out;
}

/// The LRGB technique: the palette supplies only colour, while brightness and
/// all fine detail come from the photo itself.
void _keepLuminance(Doc d, Img out, double amount) {
  final w = out.w, h = out.h, n = out.n;
  final src = d.img.toRgb();
  final r = out.p[0], g = out.p[1], b = out.p[2];
  // Red counts more than in daylight photos: that is where the nebula is.
  final l = Float32List(n);
  for (var i = 0; i < n; i++) {
    final a = src.p[0][i], c = (src.p[1][i] + src.p[2][i]) / 2;
    l[i] = 0.5 * math.max(a, c) + 0.3 * a + 0.2 * c;
  }
  final glare = _glare(d);
  for (var i = 0; i < n; i++) {
    final y = 0.30 * r[i] + 0.50 * g[i] + 0.20 * b[i];
    final t = y + amount * (l[i] - y);
    if (y < 1e-4) continue;
    final q = t / y;
    // Colour as offsets from grey, relative to brightness.
    var a = r[i] * q - t, c = g[i] * q - t, e = b[i] * q - t;
    // Real light never saturates fully; very bright parts drift to white.
    final m = math.max(a.abs(), math.max(c.abs(), e.abs()));
    final lim = 0.75 * t + 0.02;
    var k = m > 0 ? 1 / (1 + math.pow(m / lim, 3) * 0.5) : 1.0;
    k *= 1 - 0.75 * _smooth(0.6, 1, t);
    if (glare != null) k *= 1 - glare[i];
    a *= k;
    c *= k;
    e *= k;
    // Shrink the colour rather than clip it, which would shift the hue.
    final top = math.max(a, math.max(c, e));
    if (t + top > 1 && top > 0) {
      final f = (1 - t) / top;
      a *= f;
      c *= f;
      e *= f;
    }
    r[i] = clamp01(t + a);
    g[i] = clamp01(t + c);
    b[i] = clamp01(t + e);
  }
  assert(w * h == n);
}

/// Surroundings of very bright stars, whose glow is white starlight and must
/// not be coloured as if it were OIII.
Float32List? _glare(Doc d) {
  final s = d.stars;
  if (s == null) return null;
  final w = s.w, h = s.h;
  final small = math.min(w, h);
  final l = s.luminance();
  final r = math.max(2, small ~/ 180);
  final core = extremum(l, w, h, r, max: false);
  var any = false;
  for (var i = 0; i < core.length; i++) {
    core[i] = core[i] > 0.35 ? 1 : 0;
    any |= core[i] > 0;
  }
  if (!any) return null;
  final wide = extremum(core, w, h, r * 7, max: true);
  final out = blur(wide, w, h, r * 2.5);
  return out;
}

Float32List _boost(Float32List a, double k) {
  if (k == 1) return a;
  final bg = _span(a)[0];
  final out = Float32List(a.length);
  for (var i = 0; i < a.length; i++) {
    out[i] = clamp01(a[i] <= bg ? a[i].toDouble() : bg + (a[i] - bg) * k);
  }
  return out;
}
