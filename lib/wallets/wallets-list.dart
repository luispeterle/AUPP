import 'dart:async';

import 'package:aupp/familia/familia-api.dart';
import 'package:aupp/wallets/caixinhas-vinculadas.dart';
import 'package:flutter/material.dart';
import 'package:aupp/components/ocupado.dart';
import 'package:aupp/components/wallet_icon_square.dart';
import 'package:aupp/helpers/list-utility-functions.dart';
import 'package:aupp/helpers/records-utility-functions.dart';
import 'package:aupp/models/wallet.dart';
import 'package:aupp/services/database/database-interface.dart';
import 'package:aupp/services/service-config.dart';
import 'package:aupp/wallets/edit-wallet-page.dart';

class WalletsList extends StatefulWidget {
  /// A list of wallets. When [enableManualSorting] is true, drag handles
  /// are shown and the user can reorder items. Each reorder fires
  /// [onReorderPending] with the updated list (not yet persisted).

  final List<Wallet> wallets;
  final void Function()? onChanged;
  final bool enableManualSorting;
  final void Function(List<Wallet>)? onReorderPending;

  WalletsList(
    this.wallets, {
    this.onChanged,
    this.enableManualSorting = false,
    this.onReorderPending,
  });

  @override
  _WalletsListState createState() => _WalletsListState();
}

class _WalletsListState extends State<WalletsList> {
  DatabaseInterface database = ServiceConfig.database;
  late List<Wallet> _wallets;

  /// The caixinhas linked to someone else's (her balance and the total).
  Map<int, VinculoCaixinha> _vinculos = const {};
  StreamSubscription<void>? _familiaMudou;

  @override
  void initState() {
    super.initState();
    _wallets = List.from(widget.wallets);
    if (CaixinhasVinculadas.disponivel) {
      _familiaMudou = FamiliaApi.mudou.listen((_) => _loadVinculos());
      _loadVinculos();
    }
  }

  @override
  void dispose() {
    _familiaMudou?.cancel();
    super.dispose();
  }

  Future<void> _loadVinculos() async {
    try {
      final c = await CaixinhasVinculadas.listar();
      if (mounted) setState(() => _vinculos = c.vinculos);
    } catch (_) {
      // Without the server the wallets still show, without the pills.
    }
  }

  @override
  void didUpdateWidget(WalletsList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.wallets != widget.wallets) {
      _wallets = List.from(widget.wallets);
      // A balance changed: the totals too.
      if (CaixinhasVinculadas.disponivel) _loadVinculos();
    }
  }

  void _onReorder(int oldIndex, int newIndex) {
    _wallets = moveListItem(_wallets, oldIndex, newIndex);
    setState(() {});
    if (widget.onReorderPending != null) {
      widget.onReorderPending!(List.from(_wallets));
    }
  }

  Future<void> _setAsPredefined(Wallet wallet) async {
    await Ocupado.rodar(
      context,
      () => database.setPredefinedWallet(wallet.id!),
    );
    if (widget.onChanged != null) widget.onChanged!();
  }

  void _showPredefinedSheet(Wallet wallet) {
    showModalBottomSheet(
      context: context,
      builder: (_) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 8,
                ),
                leading: Icon(
                  wallet.isPredefined
                      ? Icons.check_circle
                      : Icons.check_circle_outline,
                  size: 28,
                ),
                title: Text(
                  wallet.isPredefined
                      ? 'Já predefinido para novos registros'
                      : 'Definir como predefinido para novos registros',
                  style: const TextStyle(fontSize: 17),
                ),
                subtitle: Text(
                  'Esta carteira será pré-selecionada ao adicionar novas entradas',
                  style: const TextStyle(fontSize: 13),
                ),
                enabled: !wallet.isPredefined,
                onTap: wallet.isPredefined
                    ? null
                    : () async {
                        Navigator.pop(context);
                        await _setAsPredefined(wallet);
                      },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openEdit(Wallet wallet) async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => EditWalletPage(passedWallet: wallet)),
    );
    if (widget.onChanged != null) widget.onChanged!();
  }

  Widget _buildWalletBalanceWidget(Wallet wallet) {
    final balance = wallet.balance ?? 0.0;
    final color = getAmountColor(balance, Theme.of(context).brightness);
    final style = TextStyle(
      fontSize: 18.0,
      fontWeight: FontWeight.normal,
      color: color,
    );

    return Text(formatMoney(balance), style: style);
  }

  @override
  Widget build(BuildContext context) {
    if (_wallets.isEmpty) {
      return Column(
        children: [
          const SizedBox(height: 40),
          Image.asset('assets/images/no_entry_2.png', width: 200),
          Text(
            'Nenhuma carteira ainda.',
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 22.0),
          ),
        ],
      );
    }

    final cs = Theme.of(context).colorScheme;

    return ReorderableListView.builder(
      buildDefaultDragHandles: false,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: _wallets.length,
      onReorderItem: _onReorder,
      itemBuilder: (context, index) {
        final wallet = _wallets[index];
        final isLast = index == _wallets.length - 1;

        return Column(
          key: ValueKey(wallet.id),
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: widget.enableManualSorting
                  ? Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ReorderableDragStartListener(
                          index: index,
                          child: Icon(
                            Icons.drag_handle,
                            color: cs.onSurface.withValues(alpha: 0.35),
                          ),
                        ),
                        const SizedBox(width: 8),
                        WalletIconSquare(
                          iconEmoji: wallet.iconEmoji,
                          iconDataFromDefaultIconSet: wallet.icon,
                          backgroundColor: wallet.color,
                          overlayIcon: wallet.isPredefined ? Icons.check : null,
                        ),
                      ],
                    )
                  : WalletIconSquare(
                      iconEmoji: wallet.iconEmoji,
                      iconDataFromDefaultIconSet: wallet.icon,
                      backgroundColor: wallet.color,
                      overlayIcon: wallet.isPredefined ? Icons.check : null,
                    ),
              title: Text(wallet.name, style: const TextStyle(fontSize: 18)),
              subtitle: _vinculos[wallet.id] == null
                  ? null
                  : PillVinculo(vinculo: _vinculos[wallet.id]!),
              trailing: _buildWalletBalanceWidget(wallet),
              onTap: () => _openEdit(wallet),
              onLongPress: () => _showPredefinedSheet(wallet),
            ),
            if (!isLast) const Divider(thickness: 0.5),
          ],
        );
      },
    );
  }
}
