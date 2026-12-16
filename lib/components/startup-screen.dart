import 'package:flutter/material.dart';

/// What shows while the app opens (the data, the sync's arrivals), instead
/// of an empty splash: which step it is in, so it is clear it is working.
class StartupScreen extends StatelessWidget {
  const StartupScreen({super.key});

  /// The step shown under the spinner.
  static final step = ValueNotifier<String>('Abrindo seus dados…');

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'AUPP',
      theme: ThemeData(colorSchemeSeed: const Color(0xFF725A0B)),
      darkTheme: ThemeData(
        colorSchemeSeed: const Color(0xFF725A0B),
        brightness: Brightness.dark,
      ),
      home: Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox.square(
                dimension: 36,
                child: CircularProgressIndicator(strokeWidth: 3),
              ),
              const SizedBox(height: 20),
              ValueListenableBuilder<String>(
                valueListenable: step,
                builder: (context, text, _) => Text(text),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
