// Runs the whole workflow without the user interface:
//   dart run tool/process.dart image.fit output_folder [full|quick|stretched|easy]
import 'dart:io';

import 'package:astro_workflow/engine/codecs.dart';
import 'package:astro_workflow/engine/img.dart';
import 'package:astro_workflow/engine/neural.dart';
import 'package:astro_workflow/engine/processes.dart';

Future<void> main(List<String> a) async {
  if (a.length < 2) {
    stdout.writeln('Usage: dart run tool/process.dart image.fit output_folder [full|quick|stretched|easy]');
    exit(64);
  }
  final img = decodeAstro(File(a[0]).readAsBytesSync());
  if (img == null) {
    stdout.writeln('Unsupported file.');
    exit(1);
  }
  AiModels? ai;
  final models = '${File.fromUri(Platform.script).parent.parent.path}/assets/models';
  if (File('$models/stars.bin').existsSync() && !a.contains('classic')) {
    ai = AiModels(File('$models/stars.bin').readAsBytesSync(),
        File('$models/denoise.bin').readAsBytesSync());
  }
  Directory(a[1]).createSync(recursive: true);
  void save(String name, Img im, {bool stf = false}) {
    var o = im;
    if (stf) {
      final t = Stf.forImage(im, linked: false);
      o = im.copy();
      for (var k = 0; k < o.c; k++) {
        for (var i = 0; i < o.n; i++) {
          o.p[k][i] = clamp01(t[k].apply(o.p[k][i]));
        }
      }
    }
    File('${a[1]}/$name.jpg').writeAsBytesSync(encodeJpeg(o));
  }

  final mode = a.length > 2 ? a[2] : 'full';
  var d = Doc(img.toRgb(), linear: mode != 'stretched');
  save('00_input', d.img, stf: d.linear);
  if (mode == 'easy') {
    final t = Stats.of(img.toRgb().intensity()).median;
    d = Doc(d.img, linear: a.length > 3 ? a[3] == 'linear' : t < 0.12);
    while (d.img.n > easyMaxPixels) {
      d = d.withImg(d.img.bin(2));
    }
    d = await runAll(d, easyHead(d), ai: ai);
    save('starless', d.img);
    save('stars', d.stars!);
    final galaxy = looksBroadband(d);
    stdout.writeln(galaxy ? 'Galaxy: natural colours' : 'Nebula: Hubble palette');
    final look = easyDefaults()..addAll({if (galaxy) ...{'palette': 9, 'galaxy': 1}});
    save('easy', (await runAll(d, easyTail(look))).img);
    return;
  }
  final order = presets[const ['full', 'quick', 'stretched'].indexOf(mode)].order;
  for (var i = 0; i < order.length; i++) {
    final p = procById(order[i]);
    final sw = Stopwatch()..start();
    final before = d;
    d = await runStep(p.id, d, p.defaults(d), ai: ai);
    stdout.writeln('${p.name}: ${sw.elapsedMilliseconds} ms');
    final n = '${i + 1}'.padLeft(2, '0');
    save('${n}_${p.id}', d.img, stf: d.linear);
    if (p.showsStars) save('${n}_stars', d.stars!);
    if (p.id == 'palette') {
      for (var k = 0; k < paletteNames.length - 1; k++) {
        final v = p.defaults(before)..['palette'] = k.toDouble();
        save('palette_$k', applyPalette(before, v));
      }
    }
  }
  File('${a[1]}/final.png').writeAsBytesSync(encodePng(d.img, deep: true));
}
