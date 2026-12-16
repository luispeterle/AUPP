import 'package:flutter/material.dart';

import 'tab-lock.dart';

/// The browser tab opened while another holds the app: it says so and,
/// asked, takes over (the other tab leaves).
class TabBusyApp extends StatelessWidget {
  const TabBusyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'AUPP',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: const Color(0xFF725A0B)),
      home: Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.tab_outlined, size: 48),
              const SizedBox(height: 16),
              const Text('O AUPP está aberto em outra aba.'),
              const SizedBox(height: 20),
              FilledButton(
                onPressed: takeOver,
                child: const Text('Usar aqui'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
