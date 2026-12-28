import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../app_state.dart';

class Viewer extends StatelessWidget {
  final AppState state;
  const Viewer({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final f = state.showBefore ? state.before : (state.after ?? state.before);
    if (state.doc == null || f == null) {
      return Container(
        color: Colors.black,
        alignment: Alignment.center,
        padding: const EdgeInsets.all(24),
        child: const Text(
          'Open a stacked image to start.\nFITS, XISF, TIFF, PNG or JPEG.',
          textAlign: TextAlign.center,
          style: TextStyle(color: Color(0xFFA8A8A8), height: 1.5),
        ),
      );
    }
    final d = state.doc!;
    return ColoredBox(
      color: Colors.black,
      child: Stack(children: [
        Positioned.fill(
          child: InteractiveViewer(
            maxScale: 12,
            child: Center(
              child: AspectRatio(
                aspectRatio: f.image.width / f.image.height,
                child: LayoutBuilder(
                  builder: (context, box) => GestureDetector(
                    onTapUp: state.detail
                        ? null
                        : (t) => state.inspect(Offset(
                              t.localPosition.dx / box.maxWidth,
                              t.localPosition.dy / box.maxHeight,
                            )),
                    child: RawImage(
                      image: f.image,
                      fit: BoxFit.fill,
                      filterQuality: FilterQuality.medium,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        Positioned(
          left: 8,
          top: 8,
          child: IgnorePointer(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (!state.easy)
                _Tag(d.linear
                    ? (state.autoStretch ? 'Linear, screen stretch on' : 'Linear')
                    : 'Stretched'),
              if (state.showBefore) const _Tag('Before'),
              if (state.detail) const _Tag('Detail'),
            ]),
          ),
        ),
        Positioned(
          right: 8,
          top: 8,
          child: IgnorePointer(
            child: CustomPaint(
              size: const Size(120, 56),
              painter: HistogramPainter(f.hist),
            ),
          ),
        ),
        Positioned(
          right: 4,
          bottom: 4,
          child: Row(children: [
            if (d.linear && !state.easy)
              _ToolButton(
                icon: Icons.brightness_6,
                tip: 'Screen stretch (view only)',
                on: state.autoStretch,
                onTap: () => state.toggle(stretch: !state.autoStretch),
              ),
            _ToolButton(
              icon: state.detail ? Icons.fit_screen : Icons.center_focus_strong,
              tip: state.detail
                  ? 'Show the whole image'
                  : 'Zoom to detail (or tap the image)',
              on: state.detail,
              onTap: () => state.toggle(zoom: !state.detail),
            ),
            if (state.easy ? state.easyReady : state.proc != null)
              _ToolButton(
                icon: Icons.compare,
                tip: 'Show before',
                on: state.showBefore,
                onTap: () => state.toggle(beforeView: !state.showBefore),
              ),
          ]),
        ),
      ]),
    );
  }
}

class _Tag extends StatelessWidget {
  final String text;
  const _Tag(this.text);

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(bottom: 4),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: const Color(0xB3000000),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Text(text, style: const TextStyle(fontSize: 12)),
      );
}

class _ToolButton extends StatelessWidget {
  final IconData icon;
  final String tip;
  final bool on;
  final VoidCallback onTap;
  const _ToolButton(
      {required this.icon, required this.tip, required this.on, required this.onTap});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.all(4),
        child: IconButton(
          tooltip: tip,
          isSelected: on,
          style: IconButton.styleFrom(
            backgroundColor: const Color(0xB3000000),
            foregroundColor:
                on ? Theme.of(context).colorScheme.primary : Colors.white,
          ),
          onPressed: onTap,
          icon: Icon(icon),
        ),
      );
}

class HistogramPainter extends CustomPainter {
  final List<Int32List> hist;
  HistogramPainter(this.hist);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = const Color(0x99000000));
    if (hist.length < 3) return;
    const colors = [Color(0xFFE5534B), Color(0xFF57AB5A), Color(0xFF6CA4F8)];
    var top = 1;
    for (final h in hist) {
      for (var i = 1; i < 255; i++) {
        top = math.max(top, h[i]);
      }
    }
    for (var k = 0; k < 3; k++) {
      final path = Path();
      for (var i = 0; i < 256; i++) {
        // Square root scale keeps faint nebulosity visible.
        final v = math.sqrt(math.min(1.0, hist[k][i] / top));
        final x = i / 255 * size.width, y = size.height * (1 - v);
        i == 0 ? path.moveTo(x, y) : path.lineTo(x, y);
      }
      canvas.drawPath(
          path,
          Paint()
            ..color = colors[k]
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.2);
    }
  }

  @override
  bool shouldRepaint(HistogramPainter old) => !identical(old.hist, hist);
}
