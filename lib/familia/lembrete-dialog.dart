import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'familia-api.dart';
import 'familia-secao.dart';

const repeticoes = {
  'nunca': 'Não repete',
  'mensal': 'Todo mês',
  'anual': 'Todo ano',
};

/// A new reminder or [atual] changed, to save; `null` when cancelled. The
/// switch to share shows only with someone to share with ([outros]) and on
/// one's own reminders.
Future<Lembrete?> editarLembrete(
  BuildContext context, {
  Lembrete? atual,
  List<Pessoa> outros = const [],
}) => showDialog<Lembrete>(
  context: context,
  builder: (context) => _Editar(atual: atual, outros: outros),
);

/// [editarLembrete] and then saves it; true when saved.
Future<bool> salvarComDialogo(
  BuildContext context, {
  Lembrete? atual,
  List<Pessoa> outros = const [],
}) async {
  final l = await editarLembrete(context, atual: atual, outros: outros);
  if (l == null || !context.mounted) return false;
  return mudarNoServidor(context, () => FamiliaApi.salvarLembrete(l));
}

class _Editar extends StatefulWidget {
  const _Editar({this.atual, required this.outros});

  final Lembrete? atual;
  final List<Pessoa> outros;

  @override
  State<_Editar> createState() => _EditarState();
}

class _EditarState extends State<_Editar> {
  late final _titulo = TextEditingController(text: widget.atual?.titulo);
  late DateTime _dia = widget.atual?.dia ?? _hoje();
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
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancelar'),
        ),
        FilledButton(onPressed: _salvar, child: const Text('Salvar')),
      ],
    );
  }
}
