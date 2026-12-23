import 'package:aupp/records/merchant-brands.dart';
import 'package:aupp/records/components/record-icon.dart';
import 'package:aupp/people/spaces.dart';
import 'package:aupp/people/space-prefs.dart';
import 'package:aupp/api/api-sql.dart';
import 'package:aupp/dashboard/proximos.dart';
import 'package:aupp/components/ocupado.dart';
import 'package:aupp/people/person-view.dart';
import 'package:aupp/people/view-wallets.dart';
import 'package:aupp/accounts/money-accounts.dart';

import 'dart:async';
import 'dart:math' show max;
import 'dart:ui' show FontFeature, ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:aupp/desktop/desktop-layout.dart';
import 'package:aupp/budget_plan/budget-plan.dart';
import 'package:aupp/budget_plan/budget-plan-groups.dart';
import 'package:aupp/budget_plan/budget-plan-page.dart';
import 'package:aupp/budget_plan/budget-plan-service.dart';
import 'package:aupp/components/known-tags.dart';
import 'package:aupp/components/missing-payment-code-icon.dart';
import 'package:aupp/components/due-date-badge.dart';
import 'package:aupp/dinzo/payment-launcher.dart';
import 'package:aupp/records/edit-record-page.dart';
import 'package:aupp/dinzo/dinzo-models.dart';
import 'package:aupp/helpers/records-utility-functions.dart';
import 'package:aupp/models/record.dart';
import 'package:aupp/models/wallet.dart';
import 'package:aupp/records/records-list-page.dart';
import 'package:aupp/statistics/statistics-page.dart';
import 'package:aupp/records/controllers/tab_records_controller.dart';
import 'package:aupp/services/database/data-changes.dart';
import 'package:aupp/services/recurrent-record-service.dart';
import 'package:aupp/services/service-config.dart';
import 'package:aupp/wallets/wallets-tab-page.dart';
import 'package:aupp/dinzo/dinzo-sync-service.dart';

import 'package:aupp/services/home-widget-service.dart';
import 'package:aupp/api/api-client.dart';
import 'package:aupp/familia/compras-card.dart';
import 'package:aupp/familia/familia-api.dart';
import 'package:aupp/familia/perfil.dart';
import 'package:aupp/familia/humor-card.dart';
import 'package:aupp/livros/livros-card.dart';
import 'package:aupp/livros/livros-page.dart';
import 'package:aupp/familia/lembretes-page.dart';
import 'package:aupp/familia/lembrete-dialog.dart';
import 'package:aupp/dashboard/calendario-page.dart';

import 'dashboard-data.dart';
import 'due-bills.dart';
import 'due-today-alert.dart';

import 'package:aupp/dinzo/estimate-link.dart';

/// Home screen (pt-BR): what needs attention now. Shows the cached
/// Dinzo data at once and refreshes it in the background every time it is
/// shown; month totals and the budget split come from the local records.
class DashboardPage extends StatefulWidget {
  const DashboardPage({Key? key}) : super(key: key);

  @override
  DashboardPageState createState() => DashboardPageState();
}

class _MonthTotals {
  double income = 0;

  /// What the month really paid; [expensesTotal] = everything spent, at
  /// full value (also what caixinhas paid), shown below it.
  double expenses = 0;
  double expensesTotal = 0;

  /// Money moved to other wallets (caixinhas) and taken back from them (a
  /// purchase partly paid with one too). Not income or expenses, but it
  /// moves the balance.
  /// [invested]: to wallets in Liberdade Financeira (budget plan).
  double invested = 0;
  double setAside = 0;
  double takenBack = 0;

  /// What the estimates and the other upcoming records of the month still
  /// expect, already inside [income] and [expensesTotal].
  double plannedIncome = 0;
  double plannedExpenses = 0;

  /// [takenBack] includes what caixinhas paid of purchases, so the full
  /// amount spent is what comes off.
  double get saved => income - expensesTotal - invested - setAside + takenBack;
}

class DashboardPageState extends State<DashboardPage> {
  DashboardData? _data;
  _MonthTotals _month = _MonthTotals();

  /// The records behind [_month] and the wallets, to open them on a tap.
  List<Record> _monthRecords = [];
  Map<int, Wallet> _walletMap = {};
  BudgetPlanSnapshot? _plan;
  double? _free;

  /// What the month still expects in the Conta corrente: the estimates not
  /// linked yet (the salary, the rent) and the upcoming recurrent records.
  double _freePending = 0;

  /// Boleto / Pix occurrences still to pay this month or in the next
  /// [_billsDays] days ([naJanela]; a [Record.billingTags]
  /// recurrence, or any with a code pasted).
  List<Record> _duePayments = [];

  /// The estimates still to pay in the same window ([estimativasNaJanela]),
  /// the company's taxes among them; not the ones already a boleto above.
  List<Record> _estimativas = [];

  /// Of those (and the stored ones of today), what is due tomorrow, today or
  /// overdue up to [_billsDays] days and not marked "Já paguei": the alert
  /// at the top, with the card bills, estimates and reminders that soon.
  List<Record> _dueNow = [];

  /// "Próximas faturas" only shows what is due this soon.
  static const _billsDays = Proximos.dias;

  /// The family's things (reminders, mood, shopping list), from the server.
  InicioFamilia? _familia;
  StreamSubscription<void>? _familiaMudou;

  final _dayMonth = DateFormat('dd/MM');

  static const _monthNames = [
    'janeiro',
    'fevereiro',
    'março',
    'abril',
    'maio',
    'junho',
    'julho',
    'agosto',
    'setembro',
    'outubro',
    'novembro',
    'dezembro',
  ];

  @override
  void initState() {
    super.initState();
    DataChanges.notifier.addListener(_onDataChanged);
    // Another person shown, or an account switched on or off.
    MoneyAccounts.changes.addListener(_onDataChanged);
    _familiaMudou = FamiliaApi.mudou.listen((_) => _loadFamilia());
    onTabChange();
  }

  Future<void> _loadFamilia() async {
    try {
      final f = await FamiliaApi.inicio();
      if (mounted) setState(() => _familia = f);
      HomeWidgetService.refreshReminders();
    } catch (_) {
      // Offline: keep what is shown.
    }
  }

  @override
  void dispose() {
    DataChanges.notifier.removeListener(_onDataChanged);
    MoneyAccounts.changes.removeListener(_onDataChanged);
    _familiaMudou?.cancel();
    _reloadTimer?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  Timer? _reloadTimer;

  /// A sync applied or a record changed: recompute the local numbers once
  /// the burst of writes is over.
  void _onDataChanged() {
    _reloadTimer?.cancel();
    _reloadTimer = Timer(const Duration(milliseconds: 600), _loadLocal);
  }

  /// Called when the tab is shown. The Dinzo's part is the copy the server
  /// keeps (it fetches on its own); the Início never asks the Dinzo.
  Future<void> onTabChange() async {
    _loadFamilia();
    await _loadLocal();
  }

  Future<void> _loadLocal() async {
    final copia = await DashboardCache.load();
    if (mounted) setState(() => _data = copia);
    final db = ServiceConfig.database;
    final now = DateTime.now();
    final records = MoneyAccounts.withoutTransfers(await db.getAllRecords())
        .whereType<Record>();

    final defaultWallet = await db.getDefaultWallet();

    // Same numbers as the Extrato's totals (TotalWallets): transfers to/from
    // other wallets count as expense/income (see Record.countsAsExpense);
    // records in other wallets stay out.
    final wallets = await db.getAllWallets();
    // The person shown: her spending wallets (each one's, together).
    final spendingIds = ViewWallets.split(
      wallets,
      PersonView.current,
    ).spendingIds;
    // The whole month, as in the Extrato: the estimates not linked yet and
    // the upcoming recurrent records count too.
    // Far enough for the next days' boletos too, when the month ends sooner.
    final monthEnd = DateTime(now.year, now.month + 1);
    final billsEnd = DateTime(now.year, now.month, now.day + _billsDays + 1);
    var upcoming = <Record>[];
    try {
      // The person shown's recurrences only.
      upcoming = PersonView.filter(
        await RecurrentRecordService().updateRecurrentRecords(
          (billsEnd.isAfter(monthEnd) ? billsEnd : monthEnd).toUtc(),
        ),
      );
    } catch (_) {}
    bool inMonth(Record r) =>
        r.dateTime.year == now.year && r.dateTime.month == now.month;
    // The last days too: an overdue estimate already paid is not due.
    final recentFrom = DateTime(now.year, now.month, now.day - _billsDays);
    bool recent(Record r) => !r.dateTime.isBefore(recentFrom);
    EstimateLink.markMatches([
      ...records.where((r) => inMonth(r) || recent(r)),
      ...upcoming,
    ]);
    final monthRecords = TabRecordsController.withoutHidden([
      ...records.where(inMonth),
      ...upcoming.where(inMonth),
    ]).whereType<Record>().toList();
    final month = _MonthTotals();
    final counted = spendingIds.isEmpty
        ? monthRecords
        : TabRecordsController.applyTransferAwareWalletFilter(
            monthRecords,
            spendingIds,
          ).whereType<Record>().toList();
    final budget = BudgetPlan.saved;
    final walletsById = {for (final w in wallets) w.id: w};
    for (final r in realExpenses(counted)) {
      month.expenses += -(r.value ?? 0);
    }
    for (final r in counted) {
      if (r.value == null) continue;
      if (r.countsAsIncome) {
        month.income += r.value!;
        if (r.isFutureRecord) month.plannedIncome += r.value!;
      } else if (r.countsAsExpense) {
        month.expensesTotal += -r.value!;
        if (r.isFutureRecord) month.plannedExpenses += -r.value!;
      } else if (r.isInvestmentFlow) {
        month.invested += -r.value!;
      } else if (r.countsAsSetAside) {
        final to = walletsById[r.transferWalletId];
        if (r.value! < 0 && to != null && budget.isInvestmentWallet(to.name)) {
          month.invested += -r.value!;
        } else if (r.value! < 0) {
          month.setAside += -r.value!;
        } else {
          month.takenBack += r.value!;
        }
      }
    }

    BudgetPlanSnapshot? plan;
    try {
      plan = await BudgetPlanService.load(now: now);
    } catch (_) {
      plan = null;
    }

    double? free;
    var defaultIds = <int>{};
    if (defaultWallet != null) {
      final parts = ViewWallets.split(
        await db.getWalletsBalanceAsOf(now),
        PersonView.current,
      );
      free = parts.spending;
      defaultIds = parts.defaultIds;
    }

    var freePending = 0.0;
    for (final r in upcoming.where(inMonth)) {
      if (r.value == null || r.estimateMatch != null) continue;
      if (defaultIds.contains(r.walletId)) freePending += r.value!;
      if (defaultIds.contains(r.transferWalletId)) {
        freePending -= r.value!;
      }
    }

    final bills = await DueBills.find(records, upcoming);
    HomeWidgetService.saveDueDays(bills);
    // What is paid already leaves the list.
    final duePayments = bills
        .where((r) => !r.markedPaid && _daysUntil(r.dateTime) >= 0)
        .where((r) => naJanela(r.dateTime, now))
        .toList();
    final dueNow = bills.where((r) {
      final days = _daysUntil(r.dateTime);
      return !r.markedPaid && days <= 1 && days >= -_billsDays;
    }).toList();

    final estimativas = estimativasNaJanela(
      upcoming,
      now,
    ).where((r) => !duePayments.contains(r)).toList();

    if (!mounted) return;
    setState(() {
      _estimativas = estimativas;
      _duePayments = duePayments;
      _dueNow = dueNow;
      _month = month;
      _monthRecords = counted;
      _walletMap = {
        for (final w in wallets)
          if (w.id != null) w.id!: w,
      };
      _freePending = freePending;
      _plan = plan;
      _free = free;
    });
  }

  String _money(double v) => getCurrencyValueString(v);

  final ScrollController _scroll = ScrollController();
  double _offset = 0;

  /// Lower on the computer: the picture is much wider there.
  double get _heroHeight => isWideLayout(context) ? 190 : 230;

  static const _weekdays = [
    'segunda',
    'terça',
    'quarta',
    'quinta',
    'sexta',
    'sábado',
    'domingo',
  ];

  String get _greeting {
    final h = DateTime.now().hour;
    final hello = h < 5
        ? 'Boa noite'
        : h < 12
        ? 'Bom dia'
        : h < 18
        ? 'Boa tarde'
        : 'Boa noite';
    // Whoever is logged in (the server knows), never the Dinzo profile's:
    // the subscription is one person's.
    final name = _familia?.nome.trim().split(RegExp(r'\s+')).first ?? '';
    return name.isEmpty ? hello : '$hello, $name';
  }

  String get _todayLabel {
    final now = DateTime.now();
    return '${_weekdays[now.weekday - 1]}, ${now.day} de '
        '${_monthNames[now.month - 1]}';
  }

  /// The month's landscape takes the light of the hour: warm in the
  /// morning, neutral at midday, golden at sunset, deep blue at night.
  Color get _hourTint {
    final h = DateTime.now().hour;
    if (h >= 5 && h < 10) return const Color(0x33FFB74D);
    if (h >= 10 && h < 16) return const Color(0x1A000000);
    if (h >= 16 && h < 19) return const Color(0x4DFF7043);
    return const Color(0x99101A3A);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final overImage = _offset < _heroHeight - kToolbarHeight - 40;
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        title: AnimatedOpacity(
          opacity: overImage ? 0 : 1,
          duration: const Duration(milliseconds: 150),
          child: const Text('Início'),
        ),
        backgroundColor: overImage
            ? Colors.transparent
            : theme.colorScheme.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        foregroundColor: overImage ? Colors.white : null,
        systemOverlayStyle: overImage
            ? SystemUiOverlayStyle.light
            : (theme.brightness == Brightness.dark
                  ? SystemUiOverlayStyle.light
                  : SystemUiOverlayStyle.dark),
        actions: [
          // Who is logged in, over the Carteiras button.
          if (_familia?.eu case final eu?) _perfilButton(eu, overImage),
        ],
      ),
      body: NotificationListener<ScrollNotification>(
        onNotification: (n) {
          if (n.metrics.axis == Axis.vertical &&
              (n.metrics.pixels - _offset).abs() > 2) {
            setState(() => _offset = n.metrics.pixels);
          }
          return false;
        },
        child: ListView(
          controller: _scroll,
          padding: EdgeInsets.zero,
          children: [
            _buildHero(),
            Transform.translate(
              offset: const Offset(0, -28),
              child: Container(
                decoration: BoxDecoration(
                  color: theme.scaffoldBackgroundColor,
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(24),
                  ),
                ),
                padding: const EdgeInsets.only(top: 4, bottom: 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildDueNow(),
                    ..._buildFamilia(),
                    AdaptiveColumns(
                      left: [_buildMonth(), _buildBills()],
                      right: [if (_plan != null) _buildBudgetPlan(_plan!)],
                      narrow: [
                        _buildMonth(),
                        if (_plan != null) _buildBudgetPlan(_plan!),
                        _buildBills(),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHero() {
    const shadow = [Shadow(blurRadius: 8, color: Colors.black54)];
    // The month's estimates count: the big number is how the month ends.
    final pending = _freePending.abs() >= 0.005;
    return SizedBox(
      height: _heroHeight,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Parallax: the picture scrolls at half speed.
          ClipRect(
            child: Transform.translate(
              offset: Offset(0, _offset.clamp(0, _heroHeight) * 0.5),
              child: ColorFiltered(
                colorFilter: ColorFilter.mode(_hourTint, BlendMode.srcATop),
                child: Image(
                  image: getBackgroundImage(DateTime.now().month),
                  fit: BoxFit.cover,
                ),
              ),
            ),
          ),
          // Keeps the white text readable on bright pictures.
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Color(0x55000000),
                  Color(0x00000000),
                  Color(0x88000000),
                ],
                stops: [0, 0.4, 1],
              ),
            ),
          ),
          Positioned(
            left: 20,
            right: 16,
            bottom: 40,
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _greeting,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 22,
                          fontWeight: FontWeight.w600,
                          shadows: shadow,
                        ),
                      ),
                      Text(
                        _todayLabel,
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 13,
                          shadows: shadow,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        pending
                            ? 'Conta corrente no fim do mês'
                            : 'Conta corrente',
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 13,
                          shadows: shadow,
                        ),
                      ),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(
                          _free == null ? '—' : _money(_free! + _freePending),
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 34,
                            fontWeight: FontWeight.bold,
                            shadows: shadow,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                _walletsButton(shadow),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Who is logged in, by the profile's mark: edits it (mark and name), for
  /// the whole app.
  Widget _perfilButton(Pessoa eu, bool overImage) => Padding(
    // Lined up with the Carteiras button below it.
    padding: const EdgeInsets.only(right: 20),
    child: Center(
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: () async {
          if (await editarPerfil(context)) _loadFamilia();
        },
        child: DecoratedBox(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: overImage
                ? Border.all(color: Colors.white.withValues(alpha: 0.7))
                : null,
          ),
          child: Padding(
            padding: const EdgeInsets.all(2),
            child: AvatarPessoa(pessoa: eu, tamanho: 34),
          ),
        ),
      ),
    ),
  );

  /// The wallets live here instead of the bottom bar: a frosted round button
  /// over the picture.
  Widget _walletsButton(List<Shadow> shadow) {
    return Padding(
      padding: const EdgeInsets.only(left: 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ClipOval(
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
              child: Material(
                color: Colors.white.withValues(alpha: 0.18),
                shape: CircleBorder(
                  side: BorderSide(color: Colors.white.withValues(alpha: 0.45)),
                ),
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: _openWallets,
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Icon(
                      Icons.account_balance_wallet_outlined,
                      color: Colors.white,
                      size: 26,
                      shadows: shadow,
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Carteiras',
            style: TextStyle(
              color: Colors.white,
              fontSize: 12,
              fontWeight: FontWeight.w500,
              shadows: shadow,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openWallets() async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => WalletsTabPage()),
    );
    _loadLocal();
  }

  /// Mood, the shopping list, then the book being read.
  List<Widget> _buildFamilia() {
    final f = _familia;
    if (f == null) return const [];
    return [
      HumorCard(humor: f.humor, opcoes: f.humores, onChanged: _loadFamilia),
      ComprasCard(
        itens: f.compras,
        mais: f.comprasMais,
        onChanged: _loadFamilia,
      ),
      if (f.livros case final livros?)
        LivrosCard(dados: livros, onTap: () => abrirLivros(context)),
    ];
  }

  /// A block of the Início; without [title], only the card.
  Widget _section(
    String? title,
    Widget child, {
    Widget? action,
    Widget? leading,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (title != null) ...[
            Row(
              children: [
                ?leading,
                Expanded(
                  child: Text(
                    title,
                    style: Theme.of(context).textTheme.titleSmall
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
                ?action,
              ],
            ),
            const SizedBox(height: 8),
          ],
          child,
        ],
      ),
    );
  }

  // ----------------------------------------------------------------- bills

  static int _daysUntil(DateTime due) => DueBills.daysUntil(due);

  String _dueLabel(DateTime due) {
    final days = _daysUntil(due);
    if (days < 0) return 'venceu ${_dayMonth.format(due)}';
    if (days == 0) return 'vence hoje';
    if (days == 1) return 'vence amanhã';
    return 'vence em $days dias · ${_dayMonth.format(due)}';
  }

  /// "Próximos": card bills (from the Dinzo, optional), boletos and Pix
  /// (from the recurrent records), the company's taxes, the subscriptions
  /// and the family's reminders, by date.
  Widget _buildBills() {
    final familia = _familia;
    final today = DateTime.now();
    final subs =
        _data?.activeSubscriptions(person: PersonView.current) ??
        const <ActiveSubscription>[];
    final bills =
        (_data?.upcomingBills(person: PersonView.current) ??
                const <UpcomingBill>[])
            .where((b) => naJanela(b.dueDate, today))
            .toList();
    final theme = Theme.of(context);
    final outros = familia?.outros ?? const <Pessoa>[];
    final rows = <(DateTime, Widget)>[
      for (final r in _duePayments) (r.dateTime, _buildDuePayment(r)),
      for (final b in bills) (b.dueDate, _buildCardBill(b)),
      for (final r in _estimativas) (r.dateTime, _buildEstimativa(r)),
      for (final sub in assinaturasNaJanela(subs, _estimativas, today))
        (sub.nextCharge(today) ?? DateTime(9999), _buildSubscription(sub)),
      for (final l in familia?.lembretes ?? const <Lembrete>[])
        (
          l.dia,
          LembreteLinha(lembrete: l, outros: outros, onChanged: _loadFamilia),
        ),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    return _section(
      'Próximos',
      Card(
        margin: EdgeInsets.zero,
        child: rows.isEmpty
            ? Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  'Nada vencendo neste mês nem nos próximos $_billsDays dias.',
                ),
              )
            : Column(children: [for (final (_, row) in rows) row]),
      ),
      leading: IconButton(
        visualDensity: VisualDensity.compact,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
        tooltip: 'Calendário',
        icon: const Icon(Icons.calendar_month_outlined, size: 20),
        onPressed: () async {
          await Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => CalendarioPage(outros: outros)),
          );
          _loadFamilia();
          _loadLocal();
        },
      ),
      action: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_data != null)
            Text(
              'aberto ${_money(_data!.openBillsTotal(person: PersonView.current))}',
              style: theme.textTheme.bodySmall,
            ),
          if (familia != null) ...[
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: 'Lembretes',
              icon: const Icon(Icons.notifications_outlined),
              onPressed: () async {
                await Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => LembretesPage(outros: outros),
                  ),
                );
                _loadFamilia();
              },
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildCardBill(UpcomingBill b) {
    final theme = Theme.of(context);
    return ListTile(
      leading: _bankLogo(b.connector),
      title: Text(
        DinzoAccount.displayName(b.cardTitle),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        _dueLabel(b.dueDate) + (b.isEstimate ? ' · estimada' : ''),
      ),
      trailing: Text(
        _money(b.amount),
        style: theme.textTheme.titleMedium?.copyWith(
          color: b.dueDate.difference(DateTime.now()).inDays <= 3
              ? theme.colorScheme.error
              : null,
        ),
      ),
    );
  }

  /// A boleto / Pix occurrence: tap to copy or paste its code; blinks red
  /// while it has none.
  Widget _buildDuePayment(Record r) {
    final theme = Theme.of(context);
    final code = r.paymentCode;
    final kind = code != null
        ? Record.paymentCodeKind(code)
        : Record.billingKindOf(r.tags)!;
    final title = r.title == null || r.title!.trim().isEmpty
        ? r.category?.name ?? kind
        : r.title!;
    return ListTile(
      leading: r.needsPaymentCode
          ? MissingPaymentCodeIcon(kind, size: 32)
          : DueDateBadge(
              show: r.dueDateUnknown,
              child: MerchantBrands.of(r) != null
                  ? RecordIcon(r, size: 32)
                  : CircleAvatar(
                      radius: 16,
                      backgroundColor: KnownTag.of(kind)?.color,
                      child: Icon(
                        KnownTag.of(kind)?.icon ?? Icons.qr_code_2,
                        size: 16,
                        color: Colors.white,
                      ),
                    ),
            ),
      title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        '${_dueLabel(r.dateTime)} · '
        '${code == null ? '$kind sem código' : kind}',
      ),
      trailing: Text(
        _money(-(r.value ?? 0)),
        style: theme.textTheme.titleMedium?.copyWith(
          color: _daysUntil(r.dateTime) <= 3 ? theme.colorScheme.error : null,
        ),
      ),
      onTap: () async {
        if (code != null) {
          await PaymentLauncher.open(context, code);
          return;
        }
        await _openOccurrence(r);
      },
    );
  }

  /// An estimate still to pay (the rent, the company's taxes): opens it.
  Widget _buildEstimativa(Record r) {
    final theme = Theme.of(context);
    final title = r.title == null || r.title!.trim().isEmpty
        ? r.category?.name ?? 'Estimativa'
        : r.title!;
    return ListTile(
      leading: RecordIcon(r, size: 32),
      title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text('${_dueLabel(r.dateTime)} · estimativa'),
      trailing: Text(
        _money(-(r.value ?? 0)),
        style: theme.textTheme.titleMedium,
      ),
      onTap: () => _openOccurrence(r),
    );
  }

  Future<void> _openOccurrence(Record r) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => EditRecordPage(passedRecord: r, readOnly: true),
      ),
    );
    await _loadLocal();
  }

  /// "Já paguei": out of the alert until the real record comes and is linked.
  Future<void> _markPaid(Record r, bool paid) async {
    final feito = await Ocupado.rodar(context, () async {
      await RecurrentRecordService.setMarkedPaid(r, paid);
      return true;
    });
    if (feito != true) return;
    await _loadLocal();
    if (!mounted || !paid) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Marcado como pago. Quando chegar da Dinzo, é só vincular.',
        ),
        action: SnackBarAction(
          label: 'Desfazer',
          onPressed: () => _markPaid(r, false),
        ),
      ),
    );
  }

  /// Everything with a date that is due tomorrow, today or overdue: the
  /// boletos and Pix, the card bills, the estimates and the reminders.
  Widget _buildDueNow() {
    final outros = _familia?.outros ?? const <Pessoa>[];
    bool logo(DateTime d) => _daysUntil(d) <= 1;
    final linhas = <AlertaLinha>[
      for (final r in _dueNow) _alertaPagamento(r),
      for (final b
          in _data?.upcomingBills(person: PersonView.current) ??
              const <UpcomingBill>[])
        if (logo(b.dueDate))
          AlertaLinha(
            dia: b.dueDate,
            icone: Icons.credit_card,
            titulo: DinzoAccount.displayName(b.cardTitle),
            tipo: b.isEstimate ? 'Fatura estimada' : 'Fatura',
            valor: b.amount,
          ),
      for (final r in _estimativas)
        if (logo(r.dateTime))
          AlertaLinha(
            dia: r.dateTime,
            icone: Icons.event_note_outlined,
            titulo: r.title == null || r.title!.trim().isEmpty
                ? r.category?.name ?? 'Estimativa'
                : r.title!,
            tipo: 'Estimativa',
            valor: -(r.value ?? 0),
            onTap: () => _openOccurrence(r),
          ),
      for (final l in _familia?.lembretes ?? const <Lembrete>[])
        if ((l.dias ?? 99) <= 1)
          AlertaLinha(
            dia: l.dia,
            icone: Icons.notifications_outlined,
            titulo: l.titulo,
            tipo: 'Lembrete',
            onTap: () async {
              if (await salvarComDialogo(context, atual: l, outros: outros)) {
                _loadFamilia();
              }
            },
            acoes: [
              IconButton(
                tooltip: 'Feito',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.check_circle_outline),
                onPressed: () => marcarFeito(context, l, _loadFamilia),
              ),
            ],
          ),
    ]..sort((a, b) => a.dia.compareTo(b.dia));
    if (linhas.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      child: DueTodayAlert(linhas: linhas),
    );
  }

  /// A boleto or Pix: copy its code, or "Já paguei".
  AlertaLinha _alertaPagamento(Record r) {
    final code = r.paymentCode;
    final kind = code != null
        ? Record.paymentCodeKind(code)
        : Record.billingKindOf(r.tags) ?? 'Conta';
    return AlertaLinha(
      dia: r.dateTime,
      icone: KnownTag.of(kind)?.icon ?? Icons.qr_code_2,
      titulo: r.title == null || r.title!.trim().isEmpty
          ? r.category?.name ?? 'Conta'
          : r.title!,
      tipo: code == null ? '$kind sem código' : kind,
      valor: r.value ?? 0,
      onTap: () => _openOccurrence(r),
      acoes: [
        if (code != null)
          Padding(
            padding: const EdgeInsets.only(left: 4),
            child: FilledButton(
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                backgroundColor: const Color(0xFFF9A825),
                foregroundColor: Colors.black87,
              ),
              onPressed: () => PaymentLauncher.open(context, code),
              child: const Text('Copiar'),
            ),
          ),
        TextButton.icon(
          style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
          onPressed: () => _markPaid(r, true),
          icon: const Icon(Icons.check, size: 18),
          label: const Text('Já paguei'),
        ),
      ],
    );
  }

  Widget _bankLogo(String? connector) {
    final bank = connector == null ? null : KnownTag.bankIn(connector);
    if (bank != null) return BankMark(bank, size: 32);
    return const CircleAvatar(
      radius: 16,
      child: Icon(Icons.credit_card, size: 18),
    );
  }

  // ----------------------------------------------------------------- month

  /// Receitas, Despesas, Saldo: the chart of the month on that tab.
  void _openMonthChart(StatisticsTab tab) {
    final now = DateTime.now();
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => StatisticsPage(
          DateTime(now.year, now.month, 1),
          DateTime(now.year, now.month + 1, 0, 23, 59, 59),
          _monthRecords,
          walletMap: _walletMap,
          initialTab: tab,
        ),
      ),
    ).then((_) => _loadLocal());
  }

  /// Investido, Guardado, Retirado: just the records of the month.
  void _openMonthList(String label, List<Record> Function(SetAsideSplit) pick) {
    final budget = BudgetPlan.saved;
    final split = SetAsideSplit(_monthRecords, (id) {
      final to = _walletMap[id];
      return to != null && budget.isInvestmentWallet(to.name);
    });
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => RecordsListPage(
          title: '$label · ${_monthNames[DateTime.now().month - 1]}',
          records: pick(split),
        ),
      ),
    ).then((_) => _loadLocal());
  }

  Widget _buildMonth() {
    final theme = Theme.of(context);
    final brightness = theme.brightness;
    final m = _month;
    final dim = theme.colorScheme.onSurfaceVariant;
    final incomeColor = incomeAmountColor(brightness);
    final expenseColor = expenseAmountColor(brightness);
    final investedColor = budgetGroupById('liberdade')!.color;
    final savedColor = budgetGroupById('metas')!.color;

    // Fixed slots (label, amount, footnote), the same three columns in both
    // rows, so nothing moves when a footnote or a value shows up.
    Widget cell(
      String label,
      double value, {
      Color? color,
      Color? dot,
      String? note,
      bool big = true,
      VoidCallback? onTap,
    }) => Expanded(
      child: InkWell(
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                if (dot != null) ...[
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: dot,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 5),
                ],
                Flexible(
                  child: Text(
                    label,
                    style: theme.textTheme.bodySmall?.copyWith(color: dim),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 2),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                _money(value),
                style:
                    (big
                            ? theme.textTheme.titleMedium
                            : theme.textTheme.bodyLarge)
                        ?.copyWith(
                          color: value.abs() < 0.005 && !big ? dim : color,
                          fontWeight: big ? FontWeight.w700 : FontWeight.w600,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
              ),
            ),
            if (big)
              SizedBox(
                height: 16,
                child: note == null
                    ? null
                    : Text(
                        note,
                        style: theme.textTheme.labelSmall?.copyWith(color: dim),
                        overflow: TextOverflow.ellipsis,
                      ),
              ),
          ],
        ),
      ),
    );

    // Where the money that came in went: spent, invested, set aside, left.
    final cameIn = m.income + m.takenBack;
    final left = max(0.0, m.saved);
    final segments = [
      (m.expensesTotal, expenseColor),
      (m.invested, investedColor),
      (m.setAside, savedColor),
      (left, incomeColor),
    ].where((s) => s.$1 > 0.005).toList();
    final segmentsTotal = segments.fold(0.0, (t, s) => t + s.$1);
    // Wider than what came in only when more went out than came in.
    final barTotal = max(cameIn, segmentsTotal);

    return _section(
      null,
      Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  cell(
                    'Receitas',
                    m.income,
                    color: incomeColor,
                    onTap: () => _openMonthChart(StatisticsTab.income),
                    note: m.plannedIncome > 0.005
                        ? '${_money(m.plannedIncome)} previsto'
                        : null,
                  ),
                  const SizedBox(width: 12),
                  cell(
                    'Despesas',
                    m.expenses,
                    color: expenseColor,
                    dot: expenseColor,
                    onTap: () => _openMonthChart(StatisticsTab.expenses),
                    // Everything spent, at full value (also what caixinhas
                    // paid); only when it differs.
                    note: m.plannedExpenses > 0.005
                        ? '${_money(m.plannedExpenses)} previsto'
                        : m.expensesTotal > m.expenses + 0.005
                        ? 'total ${_money(m.expensesTotal)}'
                        : null,
                  ),
                  const SizedBox(width: 12),
                  cell(
                    'Saldo',
                    m.saved,
                    color: m.saved >= 0 ? incomeColor : expenseColor,
                    dot: incomeColor,
                    onTap: () => _openMonthChart(StatisticsTab.balance),
                  ),
                ],
              ),
              if (barTotal > 0.005) ...[
                const SizedBox(height: 6),
                ClipRRect(
                  borderRadius: BorderRadius.circular(5),
                  child: SizedBox(
                    height: 10,
                    child: Row(
                      children: [
                        for (final (value, color) in segments)
                          Expanded(
                            flex: max(1, (value / barTotal * 1000).round()),
                            child: Container(color: color),
                          ),
                        if (segmentsTotal < barTotal - 0.005)
                          Expanded(
                            flex: max(
                              1,
                              ((barTotal - segmentsTotal) / barTotal * 1000)
                                  .round(),
                            ),
                            child: Container(
                              color: theme.colorScheme.surfaceContainerHighest,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 10),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  cell(
                    'Investido',
                    m.invested,
                    dot: investedColor,
                    big: false,
                    onTap: () => _openMonthList('Investido', (s) => s.invested),
                  ),
                  const SizedBox(width: 12),
                  cell(
                    'Guardado',
                    m.setAside,
                    dot: savedColor,
                    big: false,
                    onTap: () => _openMonthList('Guardado', (s) => s.saved),
                  ),
                  const SizedBox(width: 12),
                  cell(
                    'Retirado',
                    m.takenBack,
                    big: false,
                    onTap: () => _openMonthList('Retirado', (s) => s.taken),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  // --------------------------------------------------------------- budgets

  Future<void> _openBudgetPlan() async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const BudgetPlanPage()),
    );
    _loadLocal();
  }

  /// The month's records behind one group, in the statistics screen,
  /// grouped by subcategory (records match their own category, never the
  /// parent's, so a parent never drags in another group's subcategory).
  Widget _buildBudgetPlan(BudgetPlanSnapshot snap) {
    final now = DateTime.now();
    return _section(
      null,
      Card(
        margin: EdgeInsets.zero,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: _openBudgetPlan,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: BudgetPlanGroups(
              snap: snap,
              from: DateTime(now.year, now.month, 1),
              to: DateTime(now.year, now.month + 1, 0, 23, 59, 59),
              onReturn: _loadLocal,
              acao: BudgetPlanGroups.ajustar(_openBudgetPlan),
            ),
          ),
        ),
      ),
    );
  }

  /// A company's tax due this month, with the preview of the next one.
  Widget _buildSubscription(ActiveSubscription s) {
    final next = s.nextCharge(DateTime.now());
    final brand = MerchantBrands.ofText(s.name);
    return ListTile(
      leading: brand == null
          ? const CircleAvatar(
              radius: 16,
              child: Icon(Icons.autorenew, size: 18),
            )
          : CircleAvatar(radius: 16, backgroundImage: AssetImage(brand.asset)),
      title: Text(s.name, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        next == null
            ? 'assinatura'
            : 'assinatura · próxima ${_dayMonth.format(next)}',
      ),
      trailing: Text(
        _money(s.amount),
        style: Theme.of(context).textTheme.titleMedium,
      ),
      onTap: Spaces.viewOnly ? null : () => _renomearAssinatura(s),
    );
  }

  /// The name the family gives it, kept on the server (empty: the Dinzo's).
  Future<void> _renomearAssinatura(ActiveSubscription s) async {
    final campo = TextEditingController(text: s.name);
    final nome = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Nome'),
        content: TextField(
          controller: campo,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          onSubmitted: (v) => Navigator.pop(context, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, campo.text),
            child: const Text('Salvar'),
          ),
        ],
      ),
    );
    campo.dispose();
    if (nome == null || nome.trim() == s.name || !mounted) return;
    final space = Spaces.current;
    try {
      await Ocupado.rodar(context, () async {
        await ApiClient.instance!.call(space, 'dinzo.assinatura', {
          'id': s.id,
          'nome': nome.trim(),
        });
        await SpacePrefs.fill(ApiSql.forSpace(space));
      });
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Sem conexão com o servidor')),
      );
      return;
    }
    await _loadLocal();
  }
}
