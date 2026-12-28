import 'package:flutter/material.dart';

import '../app_state.dart';
import '../engine/processes.dart';
import 'panel.dart';
import 'viewer.dart';

class HomePage extends StatelessWidget {
  final AppState state;
  const HomePage({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 900;
    final hasDoc = state.doc != null;
    final line = Theme.of(context).colorScheme.outlineVariant;
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 48,
        backgroundColor: const Color(0xFF1B1B1B),
        title: Text(hasDoc ? state.fileName : 'Astro Workflow',
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 16)),
        actions: state.easy ? null : [
          IconButton(
            tooltip: 'Undo',
            icon: const Icon(Icons.undo),
            onPressed: state.canUndo && !state.working
                ? () => state.restore(state.cursor - 1)
                : null,
          ),
          IconButton(
            tooltip: 'Redo',
            icon: const Icon(Icons.redo),
            onPressed: state.canRedo && !state.working
                ? () => state.restore(state.cursor + 1)
                : null,
          ),
          IconButton(
            tooltip: 'History',
            icon: const Icon(Icons.history),
            onPressed: hasDoc ? () => _history(context) : null,
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(2),
          child: state.working || state.previewing
              ? const LinearProgressIndicator(minHeight: 2)
              : const SizedBox(height: 2),
        ),
      ),
      body: SafeArea(
        child: wide
            ? Row(children: [
                if (!state.easy) ...[
                  SizedBox(width: 230, child: StepList(state: state)),
                  VerticalDivider(width: 1, color: line),
                ],
                Expanded(child: Viewer(state: state)),
                VerticalDivider(width: 1, color: line),
                SizedBox(width: 350, child: StepPanel(state: state)),
              ])
            : Column(children: [
                Expanded(flex: 11, child: Viewer(state: state)),
                if (hasDoc && !state.easy) StepStrip(state: state),
                Divider(height: 1, color: line),
                Expanded(flex: 10, child: StepPanel(state: state)),
              ]),
      ),
    );
  }

  void _history(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => ListenableBuilder(
        listenable: state,
        builder: (context, _) => ListView.builder(
          itemCount: state.history.length,
          itemBuilder: (context, i) {
            final h = state.history[i];
            return ListTile(
              dense: true,
              selected: i == state.cursor,
              enabled: h.doc != null,
              leading: Text('${i + 1}'),
              title: Text(h.title, maxLines: 3, overflow: TextOverflow.ellipsis),
              subtitle: h.doc == null
                  ? const Text('Released from memory, cannot be restored')
                  : null,
              onTap: () => state.restore(i),
            );
          },
        ),
      ),
    );
  }
}

List<String> stepNames(AppState s) => [
      'Open',
      for (final id in s.preset.order) procById(id).name,
      'Save',
    ];

bool _done(AppState s, int i) {
  if (i == 0) return s.doc != null;
  return i < s.lastStep && s.wasApplied(s.preset.order[i - 1]);
}

/// Steps on wide screens.
class StepList extends StatelessWidget {
  final AppState state;
  const StepList({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final names = stepNames(state);
    final scheme = Theme.of(context).colorScheme;
    return ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: names.length,
      itemBuilder: (context, i) => ListTile(
        dense: true,
        visualDensity: VisualDensity.compact,
        selected: i == state.step,
        enabled: state.doc != null || i == 0,
        leading: _done(state, i)
            ? Icon(Icons.check, size: 18, color: scheme.primary)
            : SizedBox(width: 18, child: Text('$i', textAlign: TextAlign.center)),
        title: Text(names[i]),
        onTap: () => state.goTo(i),
      ),
    );
  }
}

/// Steps on phones: a scrolling strip that follows the current step.
class StepStrip extends StatefulWidget {
  final AppState state;
  const StepStrip({super.key, required this.state});

  @override
  State<StepStrip> createState() => _StepStripState();
}

class _StepStripState extends State<StepStrip> {
  final _keys = <int, GlobalKey>{};
  int _shown = -1;

  @override
  Widget build(BuildContext context) {
    final s = widget.state;
    final names = stepNames(s);
    if (_shown != s.step) {
      _shown = s.step;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final c = _keys[s.step]?.currentContext;
        if (c != null && c.mounted) {
          Scrollable.ensureVisible(c,
              alignment: 0.4, duration: const Duration(milliseconds: 200));
        }
      });
    }
    return SizedBox(
      height: 48,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Row(children: [
          for (var i = 0; i < names.length; i++)
            Padding(
              key: _keys.putIfAbsent(i, GlobalKey.new),
              padding: const EdgeInsets.symmetric(horizontal: 3),
              child: ChoiceChip(
                label: Text(_done(s, i) ? '✓ ${names[i]}' : names[i]),
                showCheckmark: false,
                selected: i == s.step,
                onSelected: (_) => s.goTo(i),
              ),
            ),
        ]),
      ),
    );
  }
}
