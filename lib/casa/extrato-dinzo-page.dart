import 'package:aupp/dinzo/dinzo-api.dart';
import 'package:aupp/dinzo/dinzo-models.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

/// With the home server off: the Dinzo's statement through the Worker, month
/// by month. A name or category changed here goes to the Dinzo; the server's
/// next sync brings it home.
class ExtratoDinzoPage extends StatefulWidget {
  ExtratoDinzoPage({super.key, DinzoApi? api, DateTime? month})
    : api = api ?? DinzoApi(DinzoApi.bridgeKey),
      month = month ?? DateTime.now();

  final DinzoApi api;
  final DateTime month;

  static Route<void> route() =>
      MaterialPageRoute(builder: (_) => ExtratoDinzoPage());

  @override
  State<ExtratoDinzoPage> createState() => _ExtratoDinzoPageState();
}

class _ExtratoDinzoPageState extends State<ExtratoDinzoPage> {
  late DateTime _month = DateTime(widget.month.year, widget.month.month);
  List<DinzoTransaction>? _items;
  Map<String, DinzoCategory> _categories = {};
  Map<String, DinzoAccount> _accounts = {};
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _items = null;
      _error = null;
    });
    try {
      if (_categories.isEmpty) {
        final results = await Future.wait([
          widget.api.categories(),
          widget.api.accounts(),
        ]);
        _categories = {
          for (final c in results[0] as List<DinzoCategory>) c.id: c,
        };
        _accounts = {for (final a in results[1] as List<DinzoAccount>) a.id: a};
      }
      final end = DateTime(_month.year, _month.month + 1, 0);
      final list = await widget.api.transactions(_month, end);
      list.sort((a, b) => b.date.compareTo(a.date));
      if (mounted) setState(() => _items = list);
    } catch (e) {
      if (mounted)
        setState(() => _error = e is DinzoApiException ? e.message : '$e');
    }
  }

  void _go(int months) {
    _month = DateTime(_month.year, _month.month + months);
    _load();
  }

  Future<void> _edit(DinzoTransaction t) async {
    final name = TextEditingController(text: t.description);
    String? category = t.categoryId;
    final save = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (context) => StatefulBuilder(
        builder: (context, setSheet) => Padding(
          padding: EdgeInsets.fromLTRB(
            20,
            20,
            20,
            20 + MediaQuery.of(context).viewInsets.bottom,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: const Key('nome'),
                controller: name,
                decoration: const InputDecoration(labelText: 'Nome'),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String?>(
                initialValue: category,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Categoria'),
                items: [
                  const DropdownMenuItem(
                    value: null,
                    child: Text('Sem categoria'),
                  ),
                  for (final c
                      in _categories.values.toList()
                        ..sort((a, b) => a.title.compareTo(b.title)))
                    DropdownMenuItem(value: c.id, child: Text(c.title)),
                ],
                onChanged: (v) => setSheet(() => category = v),
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Salvar na Dinzo'),
              ),
            ],
          ),
        ),
      ),
    );
    if (save != true) return;
    try {
      final newName = name.text.trim();
      if (newName.isNotEmpty && newName != t.description) {
        await widget.api.renameTransaction(t.id, newName);
      }
      if (category != t.categoryId) {
        await widget.api.setTransactionCategory(t.id, category);
      }
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('A Dinzo não aceitou: $e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final money = NumberFormat.simpleCurrency(locale: 'pt_BR');
    final items = _items;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          toBeginningOfSentenceCase(DateFormat.yMMMM('pt_BR').format(_month)),
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.chevron_left),
            onPressed: () => _go(-1),
          ),
          IconButton(
            icon: const Icon(Icons.chevron_right),
            onPressed: () => _go(1),
          ),
        ],
      ),
      body: _error != null
          ? Center(child: Text(_error!))
          : items == null
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView.builder(
                itemCount: items.length,
                itemBuilder: (context, i) {
                  final t = items[i];
                  final value = t.type == 'DEBIT' ? -t.amount : t.amount;
                  final subtitle = [
                    DateFormat('dd/MM').format(DateTime.parse(t.date)),
                    _accounts[t.accountId]?.title,
                    _categories[t.categoryId]?.title ?? 'Sem categoria',
                  ].nonNulls.join(' · ');
                  return ListTile(
                    title: Text(t.description),
                    subtitle: Text(subtitle),
                    trailing: Text(
                      money.format(value),
                      style: TextStyle(
                        color: value < 0
                            ? theme.colorScheme.error
                            : Colors.green.shade700,
                      ),
                    ),
                    onTap: () => _edit(t),
                  );
                },
              ),
            ),
    );
  }
}
