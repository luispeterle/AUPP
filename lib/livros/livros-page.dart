import 'package:flutter/material.dart';

import 'biblioteca-view.dart';
import 'estatisticas-view.dart';
import 'grifos-view.dart';
import 'livros-tema.dart';

/// Opens the Livros screen on the tab [aba] (0 Biblioteca, 1 Grifos,
/// 2 Estatísticas), over the whole app: the root navigator, not the tab's,
/// so the app's own bottom bar goes under it.
Future<void> abrirLivros(BuildContext context, {int aba = 0}) =>
    Navigator.of(context, rootNavigator: true).push(MaterialPageRoute(builder: (_) => LivrosPage(aba: aba)));

/// The whole Livros screen, in the crosspoint-sync panel's look, with its
/// own bottom bar: Biblioteca, Grifos, Estatísticas.
class LivrosPage extends StatefulWidget {
  const LivrosPage({super.key, this.aba = 0});

  final int aba;

  @override
  State<LivrosPage> createState() => _LivrosPageState();
}

class _LivrosPageState extends State<LivrosPage> {
  late int _aba = widget.aba.clamp(0, 2);
  final _abertas = <int>{};

  @override
  Widget build(BuildContext context) {
    _abertas.add(_aba);
    final tema = livrosTema(Theme.of(context).brightness);
    return Theme(
      data: tema,
      child: Scaffold(
        appBar: AppBar(toolbarHeight: 44),
        body: SafeArea(
          top: false,
          child: IndexedStack(
            index: _aba,
            children: [
              // Each tab loads the first time it opens, then keeps its place.
              _abertas.contains(0) ? const BibliotecaView() : const SizedBox(),
              _abertas.contains(1) ? const GrifosView() : const SizedBox(),
              _abertas.contains(2) ? const EstatisticasView() : const SizedBox(),
            ],
          ),
        ),
        bottomNavigationBar: NavigationBar(
          selectedIndex: _aba,
          onDestinationSelected: (i) => setState(() => _aba = i),
          labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
          destinations: const [
            NavigationDestination(icon: Icon(Icons.menu_book_outlined), selectedIcon: Icon(Icons.menu_book), label: 'Biblioteca'),
            NavigationDestination(icon: Icon(Icons.format_quote_outlined), selectedIcon: Icon(Icons.format_quote), label: 'Grifos'),
            NavigationDestination(icon: Icon(Icons.insights_outlined), selectedIcon: Icon(Icons.insights), label: 'Estatísticas'),
          ],
        ),
      ),
    );
  }
}
