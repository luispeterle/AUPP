import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'familia-api.dart';
import 'familia-secao.dart';

const repeticoes = {
  'nunca': 'Não repete',
  'mensal': 'Todo mês',
  'anual': 'Todo ano',
};

/// What the dialog's "Apagar" answers.
const _apagar = #apagar;

Future<Object?> _abrir(
  BuildContext context,
  Lembrete? atual,
  List<Pessoa> outros,
  DateTime? dia,
) => showDialog<Object>(
  context: context,
  builder: (context) => _Editar(atual: atual, outros: outros, dia: dia),
);

/// A new reminder or [atual] changed, to save; `null` when cancelled. The
/// switch to share shows only with someone to share with ([outros]) and on
/// one's own reminders. A new one starts on [dia] (else today).
Future<Lembrete?> editarLembrete(
  BuildContext context, {
  Lembrete? atual,
  List<Pessoa> outros = const [],
  DateTime? dia,
}) async {
  final r = await _abrir(context, atual, outros, dia);
  return r is Lembrete ? r : null;
}

/// [editarLembrete] and then saves it, or deletes [atual] ("Apagar", with
/// "Desfazer"); true when it changed.
Future<bool> salvarComDialogo(
  BuildContext context, {
  Lembrete? atual,
  List<Pessoa> outros = const [],
  DateTime? dia,
}) async {
  final r = await _abrir(context, atual, outros, dia);
  if (!context.mounted) return false;
  if (r is Lembrete) {
    return mudarNoServidor(context, () => FamiliaApi.salvarLembrete(r));
  }
  if (r != _apagar || atual == null) return false;
  final messenger = ScaffoldMessenger.of(context);
  final apagou = await mudarNoServidor(
    context,
    () => FamiliaApi.apagarLembrete(atual.id),
  );
  if (apagou) {
    messenger.showSnackBar(
      SnackBar(
        content: Text('Apagado: ${atual.titulo}'),
        action: SnackBarAction(
          label: 'Desfazer',
          // Saved again with its id, owner and series (the server's undo).
          onPressed: () => FamiliaApi.salvarLembrete(atual).ignore(),
        ),
      ),
    );
  }
  return apagou;
}

class _Editar extends StatefulWidget {
  const _Editar({this.atual, required this.outros, this.dia});

  final Lembrete? atual;
  final List<Pessoa> outros;
  final DateTime? dia;

  @override
  State<_Editar> createState() => _EditarState();
}

class _EditarState extends State<_Editar> {
  late final _titulo = TextEditingController(text: widget.atual?.titulo);
  late DateTime _dia = widget.atual?.dia ?? widget.dia ?? _hoje();
  late String _repetir = widget.atual?.repetir ?? 'nunca';
  late bool _compartilhado = widget.atual?.compartilhado ?? false;

  static DateTime _hoje() {
    final n = DateTime.now();
    return DateTime(n.year, n.month, n.day);
  }

  @override
  void dispose() {
    _titulo.dispose();
    super.dispose();
  }

  void _salvar() {
    final titulo = _titulo.text.trim();
    if (titulo.isEmpty) return;
    Navigator.pop(
      context,
      Lembrete(
        id: widget.atual?.id ?? '',
        titulo: titulo,
        dia: _dia,
        repetir: _repetir,
        compartilhado: _compartilhado,
        // The same day keeps the series where it started.
        inicio: _dia == widget.atual?.dia ? widget.atual?.inicio : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final meu = widget.atual?.meu ?? true;
    return AlertDialog(
      title: Text(widget.atual == null ? 'Novo lembrete' : 'Lembrete'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _titulo,
            autofocus: widget.atual == null,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(labelText: 'Título'),
            onSubmitted: (_) => _salvar(),
          ),
          const SizedBox(height: 8),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.event),
            title: Text(DateFormat('dd/MM/yyyy').format(_dia)),
            onTap: () async {
              final d = await showDatePicker(
                context: context,
                initialDate: _dia,
                firstDate: DateTime(2000),
                lastDate: DateTime(2100),
              );
              if (d != null) setState(() => _dia = d);
            },
          ),
          DropdownButtonFormField<String>(
            initialValue: _repetir,
            items: [
              for (final MapEntry(:key, :value) in repeticoes.entries)
                DropdownMenuItem(value: key, child: Text(value)),
            ],
            onChanged: (v) => setState(() => _repetir = v!),
          ),
          if (widget.outros.isNotEmpty && meu)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(
                'Compartilhar com ${widget.outros.map((p) => p.nome).join(', ')}',
              ),
              value: _compartilhado,
              onChanged: (v) => setState(() => _compartilhado = v),
            ),
        ],
      ),
      actions: [
        if (widget.atual != null && meu)
          TextButton(
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: () => Navigator.pop(context, _apagar),
            child: const Text('Apagar'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancelar'),
        ),
        FilledButton(onPressed: _salvar, child: const Text('Salvar')),
      ],
    );
  }
}
