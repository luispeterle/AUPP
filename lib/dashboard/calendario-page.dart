import 'dart:async';

import 'package:aupp/components/known-tags.dart';
import 'package:aupp/dashboard/agenda.dart';
import 'package:aupp/dashboard/due-today-alert.dart' show amanhaLaranja;
import 'package:aupp/dinzo/dinzo-models.dart';
import 'package:aupp/dinzo/payment-launcher.dart';
import 'package:aupp/familia/familia-api.dart';
import 'package:aupp/familia/lembrete-dialog.dart';
import 'package:aupp/familia/lembretes-page.dart';
import 'package:aupp/helpers/records-utility-functions.dart';
import 'package:aupp/models/record.dart';
import 'package:aupp/records/components/record-icon.dart';
import 'package:aupp/records/edit-record-page.dart';
import 'package:aupp/records/merchant-brands.dart';
import 'package:aupp/services/database/data-changes.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

/// The calendar widget's green, for what is still days away.
const _longeVerde = Color(0xFF43A047);

const _meses = [
  'Janeiro',
  'Fevereiro',
  'Março',
  'Abril',
  'Maio',
  'Junho',
  'Julho',
  'Agosto',
  'Setembro',
  'Outubro',
  'Novembro',
  'Dezembro',
];

const _semana = [
  'segunda',
  'terça',
  'quarta',
  'quinta',
  'sexta',
  'sábado',
  'domingo',
];

String _maiuscula(String s) => s[0].toUpperCase() + s.substring(1);

DateTime _diaDe(DateTime d) => DateTime(d.year, d.month, d.day);

DateTime get _hoje => _diaDe(DateTime.now());

int _diasAte(DateTime d) => _diaDe(d).difference(_hoje).inDays;

/// The day's color, as on the widget: red on the day and overdue, orange
/// the day before, green further on.
Color _corDoDia(DateTime d) {
  final dias = _diasAte(d);
  if (dias <= 0) return const Color(0xFFE53935);
  if (dias == 1) return amanhaLaranja;
  return _longeVerde;
}

/// "1,2 mil", "350": what fits under a day.
String _compacto(double v) {
  if (v >= 1000) {
    final mil = v / 1000;
    return '${NumberFormat(mil >= 10 ? '0' : '0.#', 'pt_BR').format(mil)} mil';
  }
  return NumberFormat('0', 'pt_BR').format(v);
}

/// The Início's calendar, opened from "Próximos": the month as the home
/// screen widget draws it, with the amount of each day and what it is.
/// Swipe or the arrows change the month; a day shows only its things.
class CalendarioPage extends StatefulWidget {
  const CalendarioPage({super.key, this.outros = const []});

  /// The family, to share a reminder made here.
  final List<Pessoa> outros;

  @override
  State<CalendarioPage> createState() => _CalendarioPageState();
}

class _CalendarioPageState extends State<CalendarioPage> {
  /// The month of page [_base].
  static const _base = 1200;
  final _pagina = PageController(initialPage: _base);
  late DateTime _mes = DateTime(_hoje.year, _hoje.month);
  DateTime? _selecionado = _hoje;

  /// Each month's things, by its first day; the six weeks it shows.
  final _porMes = <DateTime, List<AgendaItem>>{};
  StreamSubscription<void>? _familiaMudou;

  @override
  void initState() {
    super.initState();
    DataChanges.notifier.addListener(_recarregar);
    _familiaMudou = FamiliaApi.mudou.listen((_) => _recarregar());
    _carregar(_mes);
  }

  @override
  void dispose() {
    DataChanges.notifier.removeListener(_recarregar);
    _familiaMudou?.cancel();
    _pagina.dispose();
    super.dispose();
  }

  DateTime _mesDaPagina(int i) => DateTime(_hoje.year, _hoje.month + i - _base);

  /// The Sunday on or before the 1st: six weeks from it.
  static DateTime _inicioGrade(DateTime mes) =>
      mes.subtract(Duration(days: mes.weekday % 7));

  Future<void> _carregar(DateTime mes) async {
    final inicio = _inicioGrade(mes);
    final itens = await Agenda.carregar(
      inicio,
      inicio.add(const Duration(days: 41)),
    );
    if (mounted) setState(() => _porMes[mes] = itens);
  }

  void _recarregar() {
    final mes = _mes;
    _porMes.removeWhere((m, _) => m != mes);
    _carregar(mes);
  }

  void _irPara(DateTime mes) {
    final i = _base + (mes.year - _hoje.year) * 12 + mes.month - _hoje.month;
    _pagina.animateToPage(
      i,
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOutCubic,
    );
  }

  Map<DateTime, List<AgendaItem>> _porDia(List<AgendaItem> itens) {
    final m = <DateTime, List<AgendaItem>>{};
    for (final i in itens) {
      (m[i.dia] ??= []).add(i);
    }
    return m;
  }

  @override
  Widget build(BuildContext context) {
    final noMesAtual = _mes.year == _hoje.year && _mes.month == _hoje.month;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Calendário'),
        actions: [
          if (!noMesAtual || _selecionado != _hoje)
            IconButton(
              tooltip: 'Hoje',
              icon: const Icon(Icons.today),
              onPressed: () {
                setState(() => _selecionado = _hoje);
                _irPara(DateTime(_hoje.year, _hoje.month));
              },
            ),
          IconButton(
            tooltip: 'Novo lembrete',
            icon: const Icon(Icons.add_alert_outlined),
            onPressed: _novoLembrete,
          ),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, c) {
          final grade = _buildGrade(context);
          final lista = _buildLista(context);
          if (c.maxWidth >= 840) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 480,
                  child: SingleChildScrollView(child: grade),
                ),
                const VerticalDivider(width: 1),
                Expanded(child: lista),
              ],
            );
          }
          return Column(
            children: [
              grade,
              const Divider(height: 1),
              Expanded(child: lista),
            ],
          );
        },
      ),
    );
  }

  /// On the day picked, else today.
  Future<void> _novoLembrete() async {
    if (await salvarComDialogo(
      context,
      outros: widget.outros,
      dia: _selecionado,
    )) {
      _recarregar();
    }
  }

  // ------------------------------------------------------------------ grid

  static const _alturaDia = 58.0;

  Widget _buildGrade(BuildContext context) {
    final theme = Theme.of(context);
    final itens = _porMes[_mes];
    final total = (itens ?? const <AgendaItem>[])
        .where(
          (i) =>
              i.aPagar && i.dia.month == _mes.month && i.dia.year == _mes.year,
        )
        .fold<double>(0, (s, i) => s + i.valor!);
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              IconButton(
                tooltip: 'Mês anterior',
                icon: const Icon(Icons.chevron_left),
                onPressed: () => _irPara(DateTime(_mes.year, _mes.month - 1)),
              ),
              Expanded(
                child: Column(
                  children: [
                    Text(
                      '${_meses[_mes.month - 1]}'
                      '${_mes.year == _hoje.year ? '' : ' ${_mes.year}'}',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    AnimatedOpacity(
                      opacity: total > 0 ? 1 : 0,
                      duration: const Duration(milliseconds: 200),
                      child: Text(
                        'a pagar ${getCurrencyValueString(total)}',
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Próximo mês',
                icon: const Icon(Icons.chevron_right),
                onPressed: () => _irPara(DateTime(_mes.year, _mes.month + 1)),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              for (final d in const ['D', 'S', 'T', 'Q', 'Q', 'S', 'S'])
                Expanded(
                  child: Center(
                    child: Text(
                      d,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 4),
          SizedBox(
            height: _alturaDia * 6,
            child: PageView.builder(
              controller: _pagina,
              onPageChanged: (i) {
                final mes = _mesDaPagina(i);
                setState(() {
                  _mes = mes;
                  final s = _selecionado;
                  if (s != null &&
                      (s.month != mes.month || s.year != mes.year)) {
                    _selecionado =
                        mes.year == _hoje.year && mes.month == _hoje.month
                        ? _hoje
                        : null;
                  }
                });
                if (!_porMes.containsKey(mes)) _carregar(mes);
              },
              itemBuilder: (context, i) => _buildMes(context, _mesDaPagina(i)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMes(BuildContext context, DateTime mes) {
    final porDia = _porDia(_porMes[mes] ?? const []);
    final inicio = _inicioGrade(mes);
    return Column(
      children: [
        for (var semana = 0; semana < 6; semana++)
          SizedBox(
            height: _alturaDia,
            child: Row(
              children: [
                for (var col = 0; col < 7; col++)
                  Expanded(
                    child: _buildDia(
                      context,
                      DateTime(
                        inicio.year,
                        inicio.month,
                        inicio.day + semana * 7 + col,
                      ),
                      mes,
                      porDia,
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildDia(
    BuildContext context,
    DateTime dia,
    DateTime mes,
    Map<DateTime, List<AgendaItem>> porDia,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final itens = porDia[dia] ?? const <AgendaItem>[];
    final aPagar = itens.where((i) => i.aPagar);
    final total = aPagar.fold<double>(0, (s, i) => s + i.valor!);
    final pagos = itens.isNotEmpty && itens.every((i) => i.pago);
    final lembretes = itens.where((i) => i.tipo == AgendaTipo.lembrete);
    final doMes = dia.month == mes.month;
    final hoje = dia == _hoje;
    final selecionado = dia == _selecionado;
    final cor = aPagar.isEmpty ? null : _corDoDia(dia);
    final fora = doMes ? 1.0 : 0.45;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => setState(() => _selecionado = selecionado ? null : dia),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        margin: const EdgeInsets.all(1.5),
        decoration: BoxDecoration(
          color: selecionado
              ? scheme.primary.withValues(alpha: 0.16)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 30,
              height: 30,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: cor?.withValues(alpha: fora),
                border: hoje
                    ? Border.all(color: scheme.onSurface, width: 1.5)
                    : pagos
                    ? Border.all(color: scheme.outline)
                    : null,
              ),
              child: Text(
                '${dia.day}',
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: cor != null || hoje
                      ? FontWeight.w700
                      : FontWeight.normal,
                  color: cor != null
                      ? Colors.white
                      : scheme.onSurface.withValues(alpha: doMes ? 0.9 : 0.3),
                ),
              ),
            ),
            const SizedBox(height: 3),
            SizedBox(
              height: 12,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (total > 0)
                    Flexible(
                      child: Text(
                        _compacto(total),
                        maxLines: 1,
                        overflow: TextOverflow.clip,
                        style: TextStyle(
                          fontSize: 9.5,
                          height: 1.2,
                          fontFeatures: const [FontFeature.tabularFigures()],
                          color: scheme.onSurfaceVariant.withValues(
                            alpha: fora,
                          ),
                        ),
                      ),
                    ),
                  if (lembretes.isNotEmpty)
                    Padding(
                      padding: EdgeInsets.only(left: total > 0 ? 3 : 0),
                      child: Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: lembreteAzul.withValues(alpha: fora),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ------------------------------------------------------------------ list

  Widget _buildLista(BuildContext context) {
    final theme = Theme.of(context);
    final itens = _porMes[_mes];
    if (itens == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final selecionado = _selecionado;
    final noMesAtual = _mes.year == _hoje.year && _mes.month == _hoje.month;
    final visiveis = selecionado != null
        ? itens.where((i) => i.dia == selecionado).toList()
        : itens
              .where(
                (i) =>
                    (i.dia.month == _mes.month && i.dia.year == _mes.year) ||
                    // Last month's overdue, still to pay.
                    (noMesAtual && i.aPagar && _diasAte(i.dia) < 0),
              )
              .toList();
    if (visiveis.isEmpty) {
      return Center(
        child: Text(
          selecionado != null ? 'Nada neste dia' : 'Nada neste mês',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }
    final porDia = _porDia(visiveis);
    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        for (final MapEntry(key: dia, value: doDia) in porDia.entries) ...[
          _cabecalho(theme, dia, doDia),
          for (final i in doDia) _linha(context, i),
        ],
      ],
    );
  }

  Widget _cabecalho(ThemeData theme, DateTime dia, List<AgendaItem> itens) {
    final dias = _diasAte(dia);
    final nome = switch (dias) {
      0 => 'Hoje',
      1 => 'Amanhã',
      -1 => 'Ontem',
      _ => _maiuscula(_semana[dia.weekday - 1]),
    };
    final total = itens
        .where((i) => i.aPagar)
        .fold<double>(0, (s, i) => s + i.valor!);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 2),
      child: Row(
        children: [
          Text(
            nome,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
              color:
                  dias <= 1 &&
                      itens.any(
                        (i) => i.aPagar || i.tipo == AgendaTipo.lembrete,
                      )
                  ? _corDoDia(dia)
                  : null,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            '${dia.day} de ${_meses[dia.month - 1].toLowerCase()}',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const Spacer(),
          if (total > 0)
            Text(
              getCurrencyValueString(total),
              style: theme.textTheme.bodySmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
        ],
      ),
    );
  }

  Widget _linha(BuildContext context, AgendaItem i) {
    if (i.lembrete case final l?) {
      return LembreteLinha(
        lembrete: l,
        outros: widget.outros,
        onChanged: _recarregar,
      );
    }
    final theme = Theme.of(context);
    final dias = _diasAte(i.dia);
    final atrasado = dias < 0 && i.aPagar;
    final (
      Widget icone,
      String titulo,
      String tipo,
      VoidCallback? toque,
    ) = switch (i.tipo) {
      AgendaTipo.pagamento => _pagamento(i.record!),
      AgendaTipo.estimativa => (
        RecordIcon(i.record!, size: 32),
        _tituloDe(i.record!, 'Estimativa'),
        'estimativa',
        () => _abrir(i.record!),
      ),
      AgendaTipo.fatura => (
        _logoBanco(i.fatura!.connector),
        DinzoAccount.displayName(i.fatura!.cardTitle),
        i.fatura!.isEstimate ? 'fatura estimada' : 'fatura',
        null,
      ),
      AgendaTipo.assinatura => (
        _logoAssinatura(i.assinatura!.name),
        i.assinatura!.name,
        'assinatura',
        null,
      ),
      AgendaTipo.lembrete => throw StateError('lembrete'),
    };
    final detalhes = [
      tipo,
      if (i.pago) 'pago',
      if (atrasado) 'venceu ${DateFormat('dd/MM').format(i.dia)}',
    ];
    return Opacity(
      opacity: i.pago ? 0.55 : 1,
      child: ListTile(
        dense: true,
        leading: icone,
        title: Text(titulo, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text(
          detalhes.join(' · '),
          style: atrasado ? TextStyle(color: theme.colorScheme.error) : null,
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (i.pago)
              const Padding(
                padding: EdgeInsets.only(right: 6),
                child: Icon(Icons.check, size: 16),
              ),
            Text(
              getCurrencyValueString(i.valor ?? 0),
              style: theme.textTheme.titleSmall?.copyWith(
                color: i.aPagar && dias <= 1 ? _corDoDia(i.dia) : null,
                decoration: i.pago ? TextDecoration.lineThrough : null,
              ),
            ),
          ],
        ),
        onTap: toque,
      ),
    );
  }

  String _tituloDe(Record r, String senao) =>
      r.title == null || r.title!.trim().isEmpty
      ? r.category?.name ?? senao
      : r.title!;

  /// A boleto or Pix: with its code, tap copies it; without, opens it.
  (Widget, String, String, VoidCallback?) _pagamento(Record r) {
    final code = r.paymentCode;
    final kind = code != null
        ? Record.paymentCodeKind(code)
        : Record.billingKindOf(r.tags) ?? 'Conta';
    final tag = KnownTag.of(kind);
    return (
      MerchantBrands.of(r) != null
          ? RecordIcon(r, size: 32)
          : CircleAvatar(
              radius: 16,
              backgroundColor: tag?.color,
              child: Icon(
                tag?.icon ?? Icons.qr_code_2,
                size: 16,
                color: Colors.white,
              ),
            ),
      _tituloDe(r, kind),
      code == null && !r.markedPaid
          ? '${kind.toLowerCase()} sem código'
          : kind.toLowerCase(),
      code != null && !r.markedPaid
          ? () => PaymentLauncher.open(context, code)
          : () => _abrir(r),
    );
  }

  Widget _logoBanco(String? connector) {
    final bank = connector == null ? null : KnownTag.bankIn(connector);
    if (bank != null) return BankMark(bank, size: 32);
    return const CircleAvatar(
      radius: 16,
      child: Icon(Icons.credit_card, size: 18),
    );
  }

  Widget _logoAssinatura(String nome) {
    final brand = MerchantBrands.ofText(nome);
    return brand == null
        ? const CircleAvatar(radius: 16, child: Icon(Icons.autorenew, size: 18))
        : CircleAvatar(radius: 16, backgroundImage: AssetImage(brand.asset));
  }

  Future<void> _abrir(Record r) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => EditRecordPage(passedRecord: r, readOnly: true),
      ),
    );
    _recarregar();
  }
}
