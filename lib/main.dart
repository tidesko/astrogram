import 'package:flutter/material.dart';

import 'app_state.dart';
import 'ui/home.dart';

void main() => runApp(const AstroApp());

class AstroApp extends StatefulWidget {
  const AstroApp({super.key});

  @override
  State<AstroApp> createState() => _AstroAppState();
}

class _AstroAppState extends State<AstroApp> {
  final state = AppState();

  @override
  void dispose() {
    state.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Neutral greys around the image, so they do not bias colour decisions.
    final scheme = ColorScheme.fromSeed(
      seedColor: const Color(0xFF4FB3AB),
      brightness: Brightness.dark,
    ).copyWith(
      surface: const Color(0xFF1B1B1B),
      onSurface: const Color(0xFFE6E6E6),
      onSurfaceVariant: const Color(0xFFA8A8A8),
      outlineVariant: const Color(0xFF343434),
    );
    return MaterialApp(
      title: 'Astro Workflow',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: scheme,
        scaffoldBackgroundColor: const Color(0xFF121212),
        sliderTheme: const SliderThemeData(trackHeight: 3),
      ),
      home: ListenableBuilder(
        listenable: state,
        builder: (context, _) => HomePage(state: state),
      ),
    );
  }
}
