import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:aupp/budget_plan/budget-plan.dart';
import 'package:aupp/helpers/records-utility-functions.dart';
import 'package:aupp/models/record.dart';
import 'package:aupp/models/wallet.dart';
import 'package:aupp/services/database/sqlite-database.dart';
import 'package:aupp/services/service-config.dart';

/// A purchase paid partly with a caixinha. The
/// purchase stays one record, linked to Dinzo, in its wallet; the caixinha's
/// part is a transfer caixinha → that wallet on the same day, keyed
/// `livre:split:<dinzo_id>` ([Record.splitPrefix]). Balances come out right
/// (the caixinha pays its part) and the budget counts the part in the
/// purchase's group as not spent from this month's income
/// ([BudgetPlanUsage.compute]). Deleting the purchase deletes the part.
class SplitPayment {
  static String keyFor(String dinzoId) => '${Record.splitPrefix}$dinzoId';

  /// Purchases that can have a part paid with a caixinha.
  static bool supports(Record? r) =>
      r != null &&
      r.id != null &&
      r.dinzoId != null &&
      !r.dinzoId!.startsWith('livre:') &&
      r.transferWalletId == null &&
      (r.value ?? 0) < 0;

  static Future<Record?> partOf(Record purchase) async {
    final db = (await SqliteDatabase.instance.database)!;
    final rows = await db.query(
      'records',
      columns: ['id'],
      where: 'dinzo_id = ?',
      whereArgs: [keyFor(purchase.dinzoId!)],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return ServiceConfig.database.getRecordById(rows.first['id'] as int);
  }

  /// Caixinhas that can pay: every other wallet.
  static Future<List<Wallet>> payers(Record purchase) async {
    final db = ServiceConfig.database;
    final wallets = await db.getAllWallets();
    final defaultId = (await db.getDefaultWallet())?.id;
    return [
      for (final w in wallets)
        if (!w.isArchived &&
            w.id != purchase.walletId &&
            !BudgetPlan.isBaseWallet(w, defaultId))
          w,
    ];
  }

  static Future<void> save(Record purchase, Wallet from, double amount) async {
    final existing = await partOf(purchase);
    final part = Record(
      -amount,
      '${purchase.title} · ${from.name}',
      null,
      purchase.utcDateTime,
      timeZoneName: purchase.timeZoneName,
      description: 'Parte paga com a caixinha',
      walletId: from.id,
      transferWalletId: purchase.walletId,
      dinzoId: keyFor(purchase.dinzoId!),
      tags: {'Virtual'},
    );
    if (existing == null) {
      await ServiceConfig.database.addRecord(part);
    } else {
      part.id = existing.id;
      await ServiceConfig.database.updateRecordById(existing.id, part);
    }
  }

  /// The caixinha paid all of the purchase: nothing of it counts in the
  /// month.
  static bool paysAll(Record purchase, Record part) =>
      (part.value ?? 0).abs() >= (purchase.value ?? 0).abs() - 0.005;

  static Future<void> remove(Record purchase) async {
    final existing = await partOf(purchase);
    if (existing != null) {
      await ServiceConfig.database.deleteRecordById(existing.id);
    }
  }
}

/// "Pago com caixinha" of an existing purchase, beside its wallet (edit
/// record page): what the caixinha paid, or that it paid it all.
class SplitPaymentButton extends StatefulWidget {
  final Record purchase;

  const SplitPaymentButton({super.key, required this.purchase});

  @override
  State<SplitPaymentButton> createState() => _SplitPaymentButtonState();
}

class _SplitPaymentButtonState extends State<SplitPaymentButton> {
  Record? _part;
  List<Wallet> _payers = [];
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final part = await SplitPayment.partOf(widget.purchase);
    final payers = await SplitPayment.payers(widget.purchase);
    if (!mounted) return;
    setState(() {
      _part = part;
      _payers = payers;
      _loaded = true;
    });
  }

  String? get _payerName =>
      _payers.where((w) => w.id == _part?.walletId).firstOrNull?.name;

  @override
  Widget build(BuildContext context) {
    if (!_loaded || (_payers.isEmpty && _part == null)) {
      return const SizedBox.shrink();
    }
    final part = _part;
    final payer = _payerName ?? 'outra carteira';
    final text = part == null
        ? 'Pago com caixinha'
        : SplitPayment.paysAll(widget.purchase, part)
        ? 'Pago com $payer'
        : '${getCurrencyValueString(part.value?.abs() ?? 0)} de $payer';
    final scheme = Theme.of(context).colorScheme;
    final color = part == null ? scheme.onSurfaceVariant : Colors.purple;
    return Tooltip(
      message: part == null
          ? 'Parte desta compra saiu de uma caixinha'
          : 'A parte da caixinha não conta no orçamento do mês',
      child: InkWell(
        onTap: _edit,
        borderRadius: BorderRadius.circular(18),
        child: Container(
          constraints: const BoxConstraints(maxWidth: 150, minHeight: 36),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: color.withValues(alpha: 0.6)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.savings_outlined, size: 18, color: color),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  text,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13, color: color),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _edit() async {
    final purchaseTotal = (widget.purchase.value ?? 0).abs();
    var wallet =
        _payers.where((w) => w.id == _part?.walletId).firstOrNull ??
        _payers.firstOrNull;
    // The part saved; else all the caixinha has, up to the purchase.
    String fill(Wallet? w) {
      final saved = w != null && w.id == _part?.walletId
          ? (_part!.value ?? 0).abs()
          : 0.0;
      final most = math.min(
        purchaseTotal,
        math.max((w?.balance ?? 0) + saved, 0.0),
      );
      return most < 0.005 ? '' : most.toStringAsFixed(2).replaceAll('.', ',');
    }

    var filled = _part == null
        ? fill(wallet)
        : (_part!.value?.abs() ?? 0).toStringAsFixed(2).replaceAll('.', ',');
    final controller = TextEditingController(text: filled)
      ..selection = TextSelection(baseOffset: 0, extentOffset: filled.length);
    String? error;
    final result = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => StatefulBuilder(
        builder: (context, setSheet) => Padding(
          padding: EdgeInsets.fromLTRB(
            24,
            0,
            24,
            24 + MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Parte paga com caixinha',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 4),
              Text(
                'Compra de ${getCurrencyValueString(purchaseTotal)}. A parte '
                'da caixinha sai dela e não conta no orçamento do mês.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<int>(
                initialValue: wallet?.id,
                decoration: const InputDecoration(labelText: 'Caixinha'),
                items: [
                  for (final w in _payers)
                    DropdownMenuItem(value: w.id, child: Text(w.name)),
                ],
                onChanged: (id) => setSheet(() {
                  wallet = _payers.firstWhere((w) => w.id == id);
                  // Follows the caixinha unless typed by hand.
                  if (controller.text == filled) {
                    filled = fill(wallet);
                    controller.text = filled;
                  }
                }),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: controller,
                autofocus: _part == null,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
                ],
                decoration: InputDecoration(
                  labelText: 'Valor da caixinha',
                  errorText: error,
                ),
              ),
              const SizedBox(height: 20),
              Row(
                children: [
                  if (_part != null)
                    TextButton(
                      onPressed: () => Navigator.pop(context, 'remove'),
                      child: const Text('Tirar'),
                    ),
                  const Spacer(),
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Cancelar'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () {
                      final amount = _parse(controller.text);
                      if (wallet == null) {
                        setSheet(() => error = 'Escolha a caixinha');
                      } else if (amount == null || amount <= 0) {
                        setSheet(() => error = 'Valor inválido');
                      } else if (amount > purchaseTotal) {
                        setSheet(
                          () => error =
                              'Maior que a compra '
                              '(${getCurrencyValueString(purchaseTotal)})',
                        );
                      } else {
                        Navigator.pop(context, 'save');
                      }
                    },
                    child: const Text('Salvar'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    if (result == 'save') {
      await SplitPayment.save(
        widget.purchase,
        wallet!,
        _parse(controller.text)!,
      );
    } else if (result == 'remove') {
      await SplitPayment.remove(widget.purchase);
    }
    controller.dispose();
    await _load();
  }

  static double? _parse(String text) {
    final t = text.trim();
    if (t.isEmpty) return null;
    // "1.234,56" → 1234.56; "600,5" → 600.5; "600.50" → 600.50
    final normalized = t.contains(',')
        ? t.replaceAll('.', '').replaceAll(',', '.')
        : t;
    return double.tryParse(normalized);
  }
}
