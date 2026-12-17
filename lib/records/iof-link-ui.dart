import 'dart:math' as math;

import 'package:aupp/components/ocupado.dart';
import 'package:aupp/components/category_icon_circle.dart';
import 'package:aupp/dinzo/dinzo-sync-service.dart';
import 'package:aupp/helpers/datetime-utility-functions.dart';
import 'package:aupp/helpers/records-utility-functions.dart';
import 'package:aupp/models/record.dart';
import 'package:aupp/records/iof-link.dart';
import 'package:flutter/material.dart';

const _amber = Color(0xFFF9A825);

/// The link icon of the estimates, standing up.
class IofLinkIcon extends StatelessWidget {
  final double size;
  final Color? color;

  const IofLinkIcon({super.key, this.size = 20, this.color});

  @override
  Widget build(BuildContext context) => Transform.rotate(
    angle: math.pi / 2,
    child: Icon(Icons.link, size: size, color: color),
  );
}

Widget _icon(Record r) => CategoryIconCircle(
  circleSize: 36,
  mainIconSize: 18,
  overlayIconSize: 13,
  iconEmoji: r.category?.iconEmoji,
  iconDataFromDefaultIconSet: r.category?.icon ?? Icons.swap_horiz,
  backgroundColor: r.category?.color,
);

/// Lists the purchases [iof] may tax (the same day first) and returns the
/// one chosen.
Future<Record?> pickIofPurchase(BuildContext context, Record iof) =>
    showModalBottomSheet<Record>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.7,
        maxChildSize: 0.95,
        builder: (context, scroll) => FutureBuilder<List<Record>>(
          future: IofLink.candidates(iof),
          builder: (context, snapshot) {
            final items = snapshot.data;
            final theme = Theme.of(context);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
                  child: Text(
                    'De qual compra é este IOF?',
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: Text(
                    '${formatMoney(iof.value ?? 0)} em '
                    '${getDateStr(iof.dateTime)}',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: items == null
                      ? const Center(child: CircularProgressIndicator())
                      : items.isEmpty
                      ? const Center(child: Text('Nenhuma compra perto'))
                      : ListView.separated(
                          controller: scroll,
                          itemCount: items.length,
                          separatorBuilder: (_, _) =>
                              const Divider(height: 1, indent: 64),
                          itemBuilder: (context, i) {
                            final p = items[i];
                            return ListTile(
                              leading: _icon(p),
                              title: Text(
                                p.title ?? p.category?.name ?? '',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                '${getDateStr(p.dateTime)} · '
                                '${p.category?.name ?? ''}',
                              ),
                              trailing: Text(
                                formatMoney(p.value ?? 0),
                                style: TextStyle(
                                  color: getRecordAmountColor(
                                    p,
                                    theme.brightness,
                                  ),
                                ),
                              ),
                              onTap: () => Navigator.pop(context, p),
                            );
                          },
                        ),
                ),
              ],
            );
          },
        ),
      ),
    );

/// Links [iof] to a purchase picked from the list, asking first. True when
/// linked.
Future<bool> linkIof(BuildContext context, Record iof) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  while (true) {
    final purchase = await pickIofPurchase(context, iof);
    if (purchase == null || !context.mounted) return false;
    final answer = await showDialog<bool>(
      context: context,
      builder: (_) => _IofLinkDialog(iof: iof, purchase: purchase),
    );
    if (answer == null) return false;
    if (!answer || !context.mounted) continue;
    final dinzoOk = await Ocupado.rodar(
      context,
      () => IofLink.link(iof, purchase),
    );
    if (dinzoOk == null) return false;
    messenger?.showSnackBar(
      SnackBar(
        content: Text(
          dinzoOk
              ? 'IOF vinculado'
              : 'IOF vinculado; não foi renomeado na Dinzo',
        ),
      ),
    );
    return true;
  }
}

class _IofLinkDialog extends StatelessWidget {
  final Record iof;
  final Record purchase;

  const _IofLinkDialog({required this.iof, required this.purchase});

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    final name = IofLink.nameFor(purchase);
    final inDinzo =
        iof.dinzoId != null && !DinzoSyncService.isSynthetic(iof.dinzoId);
    final total = (purchase.value ?? 0) + (iof.value ?? 0);
    Widget row(Record r) => ListTile(
      contentPadding: EdgeInsets.zero,
      leading: _icon(r),
      title: Text(
        r.title ?? r.category?.name ?? '',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(getDateStr(r.dateTime)),
      trailing: Text(formatMoney(r.value ?? 0)),
    );
    return AlertDialog(
      icon: const IofLinkIcon(size: 28, color: _amber),
      title: const Text('Vincular IOF?'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          row(purchase),
          row(iof),
          const SizedBox(height: 8),
          Text(
            'Total ${formatMoney(total)}. O IOF vira "$name"'
            '${inDinzo ? ', na Dinzo também' : ''}.',
            style: TextStyle(fontSize: 13.5, color: muted),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancelar'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Escolher outra'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Vincular'),
        ),
      ],
    );
  }
}

/// The record's screen. On an IOF: "Vincular à compra", or the purchase it
/// is linked to and "Desvincular". On a purchase with IOF: the total and
/// each part. Nothing otherwise (the divider below comes with it).
class IofLinkTile extends StatefulWidget {
  final Record record;

  const IofLinkTile({super.key, required this.record});

  @override
  State<IofLinkTile> createState() => _IofLinkTileState();
}

class _IofLinkTileState extends State<IofLinkTile> {
  /// The purchase of a linked IOF; the IOF charges of a purchase.
  List<Record>? _others;

  Record get _record => widget.record;
  bool get _isIof => _record.iofLink != null;

  @override
  void initState() {
    super.initState();
    if (_isIof) {
      IofLink.purchaseOf(_record).then((p) => _set([?p]));
    } else if (!IofLink.canLink(_record) && (_record.value ?? 0) < 0) {
      IofLink.chargesOf(_record).then(_set);
    }
  }

  void _set(List<Record> others) {
    if (mounted) setState(() => _others = others);
  }

  @override
  Widget build(BuildContext context) {
    final Widget tile;
    if (IofLink.canLink(_record)) {
      tile = ListTile(
        leading: const IofLinkIcon(),
        title: const Text('Vincular IOF à compra'),
        trailing: const Icon(Icons.chevron_right),
        onTap: () async {
          if (await linkIof(context, _record) && context.mounted) {
            Navigator.of(context).maybePop();
          }
        },
      );
    } else if (_isIof) {
      final purchase = _others?.firstOrNull;
      final ref = IofLink.decode(_record.iofLink)!.purchase;
      tile = ListTile(
        leading: const IofLinkIcon(color: _amber),
        title: Text('IOF de "${purchase?.title ?? ref.title ?? ''}"'),
        subtitle: Text(
          '${getDateStr(ref.utc.toLocal())} · ${formatMoney(ref.value)}'
          '${_others != null && purchase == null ? ' (não encontrada)' : ''}',
        ),
        trailing: TextButton(
          onPressed: () => _unlink([_record]),
          child: const Text('Desvincular'),
        ),
      );
    } else if (_others case final charges? when charges.isNotEmpty) {
      _record.iofParts = charges;
      tile = ListTile(
        leading: const IofLinkIcon(color: _amber),
        title: Text('Total com IOF ${formatMoney(IofLink.totalOf(_record))}'),
        subtitle: Text(
          [
            'Compra ${formatMoney(_record.value ?? 0)}',
            for (final c in charges)
              'IOF ${formatMoney(IofLink.amountOf(c))}'
                  '${c.isRefundPair ? ' (estornado)' : ''}',
          ].join(' · '),
        ),
        trailing: TextButton(
          onPressed: () => _unlink(charges),
          child: const Text('Desvincular'),
        ),
      );
    } else {
      return const SizedBox.shrink();
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [tile, const Divider(height: 1)],
    );
  }

  Future<void> _unlink(List<Record> charges) async {
    final feito = await Ocupado.rodar(context, () async {
      for (final c in charges) {
        await IofLink.unlink(c);
      }
      return true;
    });
    if (feito != true || !mounted) return;
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(const SnackBar(content: Text('IOF desvinculado')));
    Navigator.of(context).maybePop();
  }
}
