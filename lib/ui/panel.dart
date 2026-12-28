import 'package:flutter/material.dart';

import '../app_state.dart';
import '../engine/processes.dart';

/// Controls for the current step.
class StepPanel extends StatelessWidget {
  final AppState state;
  const StepPanel({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final p = state.proc;
    final Widget body;
    if (state.easy) {
      body = _EasyPanel(state: state);
    } else if (state.step == 0 || state.doc == null) {
      body = _OpenPanel(state: state);
    } else if (p == null) {
      body = _SavePanel(state: state);
    } else {
      body = _ProcPanel(key: ValueKey(p.id), state: state, proc: p);
    }
    return Column(children: [
      if (state.error != null) _Banner(state.error!, bad: true),
      if (state.notice != null) _Banner(state.notice!),
      Expanded(child: body),
    ]);
  }
}

class _Banner extends StatelessWidget {
  final String text;
  final bool bad;
  const _Banner(this.text, {this.bad = false});

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      color: bad ? c.errorContainer : c.secondaryContainer,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Text(text,
          style: TextStyle(
              color: bad ? c.onErrorContainer : c.onSecondaryContainer)),
    );
  }
}

TextStyle _title(BuildContext c) =>
    Theme.of(c).textTheme.titleMedium!.copyWith(fontWeight: FontWeight.w600);

TextStyle _note(BuildContext c) => Theme.of(c)
    .textTheme
    .bodySmall!
    .copyWith(color: Theme.of(c).colorScheme.onSurfaceVariant, height: 1.4);

// ------------------------------------------------------------- Easy mode

class _EasyPanel extends StatelessWidget {
  final AppState state;
  const _EasyPanel({required this.state});

  @override
  Widget build(BuildContext context) {
    final busy = state.working;
    if (state.autoStep != null) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Processing your photo', style: _title(context)),
          const SizedBox(height: 16),
          LinearProgressIndicator(value: state.autoProgress),
          const SizedBox(height: 12),
          Text(state.autoStep!),
        ]),
      );
    }
    if (!state.easyReady) {
      return ListView(padding: const EdgeInsets.all(16), children: [
        FilledButton.icon(
          onPressed: busy ? null : state.openImage,
          icon: const Icon(Icons.add_photo_alternate),
          label: const Text('Open photo'),
        ),
        const SizedBox(height: 12),
        Text('Gradients, noise, stars and stretching are handled for you. Then '
            'you pick the colours and save.\n\nJPEG works. The FITS file from '
            'your telescope gives a better result.', style: _note(context)),
        const SizedBox(height: 12),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: const Text('More options'),
          children: [
            _NarrowbandFiles(state: state),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: busy ? null : state.adjustSteps,
                child: const Text('Do each step myself'),
              ),
            ),
          ],
        ),
      ]);
    }
    final v = state.easyValues;
    return Column(children: [
      Expanded(
        child: ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 12), children: [
          Text('Choose colours', style: _title(context)),
          _PaletteGrid(
            state: state,
            count: 10,
            selected: v['palette']!.round(),
            onPick: (i) => state.setEasy('palette', i.toDouble()),
          ),
          if (state.paletteNote != null)
            Text(state.paletteNote!, style: _note(context)),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(child: Text('Adjust', style: _title(context))),
            IconButton(
              tooltip: 'Reset adjustments',
              onPressed: state.resetEasy,
              icon: const Icon(Icons.restart_alt),
            ),
          ]),
          for (final p in easyParams)
            _ParamField(
              param: p,
              value: v[p.id]!,
              onChanged: (x) => state.setEasy(p.id, x),
            ),
          const Divider(height: 24),
          Wrap(spacing: 8, children: [
            TextButton(
              onPressed: busy ? null : state.openImage,
              child: const Text('Open another photo'),
            ),
            TextButton(
              onPressed: busy ? null : state.adjustSteps,
              child: const Text('Adjust steps myself'),
            ),
          ]),
        ]),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
        child: Row(children: [
          Expanded(
            child: FilledButton.icon(
              onPressed: busy ? null : () => state.save(SaveFormat.jpg),
              icon: const Icon(Icons.save_alt),
              label: Text(busy ? 'Saving…' : 'Save photo'),
            ),
          ),
          const SizedBox(width: 8),
          PopupMenuButton<SaveFormat>(
            tooltip: 'Other formats',
            enabled: !busy,
            onSelected: state.save,
            itemBuilder: (context) => [
              for (final f in SaveFormat.values)
                PopupMenuItem(value: f, child: Text(f.label)),
            ],
          ),
        ]),
      ),
    ]);
  }
}

class _NarrowbandFiles extends StatelessWidget {
  final AppState state;
  const _NarrowbandFiles({required this.state});

  @override
  Widget build(BuildContext context) {
    final busy = state.working;
    final ready = state.slots.containsKey('Ha') && state.slots.containsKey('OIII');
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Separate narrowband files', style: _title(context)),
      const SizedBox(height: 4),
      Text('For mono cameras. The files must be registered to each other. SII '
          'is optional.', style: _note(context)),
      const SizedBox(height: 8),
      Wrap(spacing: 8, runSpacing: 8, children: [
        for (final b in const ['Ha', 'OIII', 'SII'])
          OutlinedButton.icon(
            onPressed: busy ? null : () => state.openSlot(b),
            icon: Icon(state.slots.containsKey(b) ? Icons.check : Icons.add),
            label: Text(b),
          ),
        FilledButton.tonal(
          onPressed: busy || !ready ? null : state.combineSlots,
          child: const Text('Combine'),
        ),
      ]),
    ]);
  }
}

// ------------------------------------------------------------------ Open

class _OpenPanel extends StatelessWidget {
  final AppState state;
  const _OpenPanel({required this.state});

  @override
  Widget build(BuildContext context) {
    final d = state.doc;
    final busy = state.working;
    return ListView(padding: const EdgeInsets.all(16), children: [
      Text('Open', style: _title(context)),
      const SizedBox(height: 4),
      Text('Use the stacked FITS file if you have it. JPEG files have already '
          'lost most of the faint signal.', style: _note(context)),
      const SizedBox(height: 12),
      FilledButton.icon(
        onPressed: busy ? null : state.openImage,
        icon: const Icon(Icons.folder_open),
        label: const Text('Open colour image'),
      ),
      const SizedBox(height: 20),
      _NarrowbandFiles(state: state),
      TextButton(
        onPressed: busy ? null : state.backToEasy,
        child: const Text('Back to easy mode'),
      ),
      if (d != null) ...[
        const Divider(height: 32),
        Text('${d.img.w} × ${d.img.h} pixels, '
            '${(d.img.n / 1e6).toStringAsFixed(1)} megapixels'),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Linear data'),
          subtitle: const Text('Turn off if the image was stretched earlier'),
          value: d.linear,
          onChanged: busy || state.cursor > 0 ? null : state.setLinear,
        ),
        if (d.img.n > 6e6)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: OutlinedButton(
              onPressed: busy ? null : state.halve,
              child: const Text('Halve resolution (faster, less noise)'),
            ),
          ),
        Text('Step order', style: _title(context)),
        const SizedBox(height: 8),
        Wrap(spacing: 8, children: [
          for (final p in presets)
            ChoiceChip(
              label: Text(p.name),
              selected: identical(p, state.preset),
              onSelected: (_) => state.setPreset(p),
            ),
        ]),
        const SizedBox(height: 4),
        Text(state.preset.note, style: _note(context)),
        const SizedBox(height: 16),
        FilledButton(
          onPressed: busy ? null : () => state.goTo(1),
          child: const Text('Start processing'),
        ),
      ],
    ]);
  }
}

// --------------------------------------------------------------- Process

class _ProcPanel extends StatelessWidget {
  final AppState state;
  final Proc proc;
  const _ProcPanel({super.key, required this.state, required this.proc});

  @override
  Widget build(BuildContext context) {
    final v = state.valuesOf(proc);
    final busy = state.working, blocked = state.blocked, advice = state.advice;
    final can = !busy && blocked == null;
    return Column(children: [
      Expanded(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          children: [
            Row(children: [
              Expanded(child: Text(proc.name, style: _title(context))),
              Tooltip(
                message: 'Live preview',
                child: Switch(
                  value: state.previewOn,
                  onChanged: (x) => state.toggle(preview: x),
                ),
              ),
              IconButton(
                tooltip: 'Reset settings',
                onPressed: state.resetValues,
                icon: const Icon(Icons.restart_alt),
              ),
            ]),
            Text(proc.piName,
                style: _note(context)
                    .copyWith(color: Theme.of(context).colorScheme.primary)),
            const SizedBox(height: 4),
            Text(proc.blurb, style: _note(context)),
            if (blocked != null || advice != null)
              Container(
                margin: const EdgeInsets.only(top: 8),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xFF2A2A2A),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(blocked ?? advice!),
              ),
            const SizedBox(height: 8),
            for (final q in proc.params)
              if (q.when == null || q.when!(v))
                q.id == 'palette'
                    ? _PaletteGrid(
                        state: state,
                        count: paletteNames.length,
                        selected: v['palette']!.round(),
                        onPick: (i) => state.setValue('palette', i.toDouble()),
                      )
                    : _ParamField(
                        param: q,
                        value: v[q.id]!,
                        onChanged: (x) => state.setValue(q.id, x),
                      ),
          ],
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
        // Wraps onto a second line when large text needs the room.
        child: Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            runSpacing: 4,
            children: [
          TextButton(
            onPressed: busy ? null : () => state.goTo(state.step + 1),
            child: const Text('Skip'),
          ),
          OutlinedButton(
            onPressed: can ? () => state.applyCurrent(advance: false) : null,
            child: const Text('Apply'),
          ),
          FilledButton(
            onPressed: can ? () => state.applyCurrent(advance: true) : null,
            child: const Text('Apply, next'),
          ),
        ]),
      ),
    ]);
  }
}

class _ParamField extends StatelessWidget {
  final Param param;
  final double value;
  final ValueChanged<double> onChanged;
  const _ParamField(
      {required this.param, required this.value, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final p = param;
    if (p.toggle) {
      return SwitchListTile(
        contentPadding: EdgeInsets.zero,
        dense: true,
        title: Text(p.label),
        subtitle: p.help == null ? null : Text(p.help!),
        value: value > 0.5,
        onChanged: (x) => onChanged(x ? 1 : 0),
      );
    }
    if (p.choices != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(p.label),
          const SizedBox(height: 4),
          Wrap(spacing: 6, runSpacing: 4, children: [
            for (var i = 0; i < p.choices!.length; i++)
              ChoiceChip(
                label: Text(p.choices![i]),
                selected: value.round() == i,
                onSelected: (_) => onChanged(i.toDouble()),
              ),
          ]),
        ]),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text(p.label)),
          Text(value.toStringAsFixed(p.decimals)),
        ]),
        if (p.help != null) Text(p.help!, style: _note(context)),
        GestureDetector(
          onDoubleTap: () => onChanged(p.def),
          child: Slider(
            value: value.clamp(p.min, p.max).toDouble(),
            min: p.min,
            max: p.max,
            divisions: p.decimals == 0 ? (p.max - p.min).round() : null,
            onChanged: onChanged,
          ),
        ),
      ]),
    );
  }
}

/// Every palette rendered on the user's own image.
class _PaletteGrid extends StatefulWidget {
  final AppState state;
  final int selected, count;
  final ValueChanged<int> onPick;
  const _PaletteGrid(
      {required this.state,
      required this.count,
      required this.selected,
      required this.onPick});

  @override
  State<_PaletteGrid> createState() => _PaletteGridState();
}

class _PaletteGridState extends State<_PaletteGrid> {
  bool _more = false;

  @override
  Widget build(BuildContext context) {
    // Never hide the palette that is in use.
    final open = _more || !mainPalettes.contains(widget.selected);
    final rest = [
      for (var i = 0; i < widget.count; i++)
        if (!mainPalettes.contains(i)) i
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _grid(context, mainPalettes),
      if (open) _grid(context, rest),
      if (mainPalettes.contains(widget.selected))
        TextButton.icon(
          onPressed: () => setState(() => _more = !_more),
          icon: Icon(_more ? Icons.expand_less : Icons.expand_more),
          label: Text(_more ? 'Fewer palettes' : 'More palettes'),
        ),
    ]);
  }

  Widget _grid(BuildContext context, List<int> items) {
    final scheme = Theme.of(context).colorScheme;
    final state = widget.state;
    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      padding: const EdgeInsets.symmetric(vertical: 8),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 116,
        mainAxisExtent: 124,
        crossAxisSpacing: 8,
        mainAxisSpacing: 8,
      ),
      itemCount: items.length,
      itemBuilder: (context, at) {
        final i = items[at];
        final on = i == widget.selected;
        return Semantics(
          button: true,
          selected: on,
          child: InkWell(
            onTap: () => widget.onPick(i),
            child: Column(children: [
              Expanded(
                child: Container(
                  width: double.infinity,
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(
                    color: Colors.black,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      width: 2,
                      color: on ? scheme.primary : scheme.outlineVariant,
                    ),
                  ),
                  child: i < state.thumbs.length
                      ? RawImage(image: state.thumbs[i], fit: BoxFit.cover)
                      : const Icon(Icons.tune),
                ),
              ),
              const SizedBox(height: 4),
              Text(paletteNames[i],
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 12, color: on ? scheme.primary : null)),
            ]),
          ),
        );
      },
    );
  }
}

// ------------------------------------------------------------------ Save

class _SavePanel extends StatelessWidget {
  final AppState state;
  const _SavePanel({required this.state});

  @override
  Widget build(BuildContext context) {
    final d = state.doc!;
    final busy = state.working;
    return ListView(padding: const EdgeInsets.all(16), children: [
      Text('Save', style: _title(context)),
      const SizedBox(height: 4),
      Text('${d.img.w} × ${d.img.h} pixels', style: _note(context)),
      if (d.stars != null)
        const Padding(
          padding: EdgeInsets.only(top: 8),
          child: Text('The stars are still on their own layer, so this saves the '
              'starless image. Run Recombine stars to put them back.'),
        ),
      if (d.linear)
        const Padding(
          padding: EdgeInsets.only(top: 8),
          child: Text('The image is still linear and will look almost black in '
              'other apps. Run Stretch first unless you want linear data.'),
        ),
      const SizedBox(height: 8),
      for (final f in SaveFormat.values)
        ListTile(
          contentPadding: EdgeInsets.zero,
          enabled: !busy,
          leading: const Icon(Icons.save_alt),
          title: Text(f.label),
          subtitle: Text(f.note),
          onTap: () => state.save(f),
        ),
      if (d.stars != null)
        TextButton(
          onPressed: busy
              ? null
              : () => state.save(SaveFormat.tiff16, starsOnly: true),
          child: const Text('Save stars-only layer (TIFF)'),
        ),
      const Divider(height: 32),
      Text('Processing log', style: _title(context)),
      const SizedBox(height: 8),
      SelectableText(state.log, style: _note(context)),
      TextButton(
        onPressed: busy ? null : state.saveLog,
        child: const Text('Save log as text'),
      ),
    ]);
  }
}
