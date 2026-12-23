import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'familia-api.dart';
import 'familia-secao.dart';
import 'lembrete-dialog.dart';

/// The reminders' blue (the calendar widget's dot too).
const lembreteAzul = Color(0xFF2196F3);

/// "hoje", "amanhã", "atrasado", "em N dias" (a week at most), else the date.
String quando(Lembrete l) => switch (l.dias) {
  final d? when d < 0 => 'atrasado',
  0 => 'hoje',
  1 => 'amanhã',
  final d? when d <= 7 => 'em $d dias',
  _ => DateFormat('dd/MM/yyyy').format(l.dia),
};

/// Marks [l] done, with "Desfazer" at the bottom; [onChanged] after each
/// change.
Future<void> marcarFeito(
  BuildContext context,
  Lembrete l,
  VoidCallback onChanged,
) async {
  final messenger = ScaffoldMessenger.of(context);
  final Lembrete antes;
  try {
    antes = await FamiliaApi.lembreteFeito(l.id);
  } catch (_) {
    messenger.showSnackBar(
      const SnackBar(content: Text('Sem conexão com o servidor')),
    );
    return;
  }
  onChanged();
  messenger.showSnackBar(
    SnackBar(
      content: Text('Feito: ${l.titulo}'),
      action: SnackBarAction(
        label: 'Desfazer',
        onPressed: () async {
          try {
            await FamiliaApi.salvarLembrete(antes);
            onChanged();
          } catch (_) {
            messenger.showSnackBar(
              const SnackBar(content: Text('Sem conexão com o servidor')),
            );
          }
        },
      ),
    ),
  );
}

/// A reminder's row: tap opens it (edit, delete); the check on the right
/// marks it done, on its open day only.
class LembreteLinha extends StatelessWidget {
  const LembreteLinha({
    super.key,
    required this.lembrete,
    required this.outros,
    required this.onChanged,
  });

  final Lembrete lembrete;
  final List<Pessoa> outros;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final l = lembrete;
    final atrasado = (l.dias ?? 0) < 0;
    final detalhes = [
      quando(l),
      if (l.repetir != 'nunca') repeticoes[l.repetir]!.toLowerCase(),
      if (!l.meu) 'de ${l.donoNome}',
    ];
    return ListTile(
      dense: true,
      leading: const Icon(Icons.notifications_outlined, color: lembreteAzul),
      title: Text(l.titulo),
      subtitle: Text(
        detalhes.join(' · '),
        style: atrasado
            ? TextStyle(color: Theme.of(context).colorScheme.error)
            : null,
      ),
      trailing: l.aberto
          ? IconButton(
              tooltip: 'Feito',
              icon: const Icon(Icons.check_circle_outline),
              onPressed: () => marcarFeito(context, l, onChanged),
            )
          : null,
      onTap: () async {
        if (await salvarComDialogo(context, atual: l, outros: outros)) {
          onChanged();
        }
      },
    );
  }
}

/// Every reminder one sees: the same actions, and swipe deletes one's own.
class LembretesPage extends StatefulWidget {
  const LembretesPage({super.key, required this.outros});

  final List<Pessoa> outros;

  @override
  State<LembretesPage> createState() => _LembretesPageState();
}

class _LembretesPageState extends State<LembretesPage> {
  List<Lembrete>? _lembretes;
  StreamSubscription<void>? _mudou;

  @override
  void initState() {
    super.initState();
    _mudou = FamiliaApi.mudou.listen((_) => _carregar());
    _carregar();
  }

  @override
  void dispose() {
    _mudou?.cancel();
    super.dispose();
  }

  Future<void> _carregar() async {
    try {
      final l = await FamiliaApi.listarLembretes();
      if (mounted) setState(() => _lembretes = l);
    } catch (_) {
      if (mounted) setState(() => _lembretes ??= const []);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final lembretes = _lembretes;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Lembretes'),
        actions: [
          IconButton(
            tooltip: 'Novo lembrete',
            icon: const Icon(Icons.add),
            onPressed: () async {
              if (await salvarComDialogo(context, outros: widget.outros)) {
                _carregar();
              }
            },
          ),
        ],
      ),
      body: lembretes == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              children: [
                for (final l in lembretes)
                  l.meu
                      ? Dismissible(
                          key: ValueKey(l.id),
                          direction: DismissDirection.endToStart,
                          background: Container(
                            color: theme.colorScheme.errorContainer,
                            alignment: Alignment.centerRight,
                            padding: const EdgeInsets.only(right: 16),
                            child: const Icon(Icons.delete_outline),
                          ),
                          onDismissed: (_) async {
                            setState(
                              () => _lembretes = [...lembretes]..remove(l),
                            );
                            await mudarNoServidor(
                              context,
                              () => FamiliaApi.apagarLembrete(l.id),
                            );
                            _carregar();
                          },
                          child: LembreteLinha(
                            lembrete: l,
                            outros: widget.outros,
                            onChanged: _carregar,
                          ),
                        )
                      : LembreteLinha(
                          lembrete: l,
                          outros: widget.outros,
                          onChanged: _carregar,
                        ),
              ],
            ),
    );
  }
}
