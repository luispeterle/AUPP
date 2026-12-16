import 'package:aupp/accounts/extrato-accounts.dart';
import 'package:aupp/accounts/money-accounts.dart';
import 'package:aupp/components/known-tags.dart';
import 'package:aupp/dashboard/dashboard-data.dart';
import 'package:aupp/dinzo/daily-money.dart';
import 'package:aupp/dinzo/dinzo-api.dart';
import 'package:aupp/dinzo/dinzo-models.dart';
import 'package:aupp/dinzo/dinzo-sync-service.dart';
import 'package:aupp/dinzo/dinzo-taxes.dart';
import 'package:aupp/helpers/records-utility-functions.dart';
import 'package:aupp/investments/investments-analytics.dart';
import 'package:aupp/investments/investments-cache.dart';
import 'package:aupp/investments/investments-page.dart' show InstitutionLogo;
import 'package:aupp/people/owner-change.dart';
import 'package:aupp/people/owner-move.dart';
import 'package:aupp/people/people.dart';
import 'package:aupp/people/person-build.dart';
import 'package:aupp/people/person-view.dart';
import 'package:aupp/services/logger.dart';
import 'package:flutter/material.dart';

/// The people, the Dinzo connections of each one (whose a connection is,
/// what each bank holds as everyday money, who uses each card), what this
/// install shows, and the Extrato's accounts and companies. Opened from the
/// person button and from the Dinzo settings.
class AccountsPage extends StatefulWidget {
  const AccountsPage({super.key});

  static Future<void> open(BuildContext context) => Navigator.push(
    context,
    MaterialPageRoute(builder: (_) => const AccountsPage()),
  );

  @override
  State<AccountsPage> createState() => _AccountsPageState();
}

class _AccountsPageState extends State<AccountsPage> {
  static final _logger = Logger.withClass(AccountsPage);
  static const _together = '*';

  List<DinzoConnection> _connections = const [];
  Map<String, DinzoAccount> _accounts = const {};
  List<DinzoInvestment> _positions = const [];
  bool _refreshing = false;

  /// Whose this install is can still be chosen ([OwnerChange.canChangeLock]).
  bool _lockFree = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final connections = ConnectionsCache.last.isEmpty
        ? await ConnectionsCache.load()
        : ConnectionsCache.last;
    final dashboard = DashboardCache.last ?? await DashboardCache.load();
    final investments = await InvestmentsCache.load();
    final lockFree = await OwnerChange.canChangeLock();
    if (!mounted) return;
    setState(() {
      _lockFree = lockFree;
      _connections = connections;
      _accounts = {
        for (final raw in dashboard?.accounts ?? const <Map<String, dynamic>>[])
          raw['id'] as String: DinzoAccount.fromJson(raw),
      };
      _positions = investments?.investments ?? const [];
    });
  }

  Future<void> _refresh() async {
    final key = DinzoSyncService.apiKey;
    if (key == null) return;
    setState(() => _refreshing = true);
    final api = DinzoApi(key);
    try {
      await ConnectionsCache.store(await api.connections());
      await DashboardCache.refresh();
      await _load();
    } catch (e, st) {
      _logger.handle(e, st, 'Failed to refresh the connections');
      _say('Não consegui buscar na Dinzo: $e');
    } finally {
      api.close();
      if (mounted) setState(() => _refreshing = false);
    }
  }

  void _say(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  /// The screens built from records and wallets load again.
  void _changed() {
    MoneyAccounts.changes.value++;
    InvestmentsCache.revision.value++;
    if (mounted) setState(() {});
  }

  String _ownerOf(DinzoConnection c) =>
      People.connectionOwner(c.id) ?? People.all.first.id;

  Set<String> get _connected => {
    for (final c in _connections) ...c.accountIds,
  };

  Future<void> _moved(Future<int> change) async {
    final moved = await change;
    _say(
      moved == 1 ? '1 lançamento movido' : '$moved lançamentos movidos',
    );
    _changed();
  }

  Future<String?> _askName(String title, {String initial = ''}) {
    final controller = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(labelText: 'Nome'),
          onSubmitted: (v) => Navigator.pop(context, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: const Text('Salvar'),
          ),
        ],
      ),
    );
  }

  Future<void> _newPerson() async {
    final name = (await _askName('Nova pessoa'))?.trim();
    if (name == null || name.isEmpty) return;
    await People.add(name);
    _changed();
  }

  Future<void> _personMenu(Person person, String choice) async {
    if (choice == 'rename') {
      final name = (await _askName(
        'Renomear',
        initial: person.name,
      ))?.trim();
      if (name == null || name.isEmpty) return;
      await People.rename(person.id, name);
    } else if (choice == 'remove') {
      final ok = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('Excluir ${person.name}?'),
          content: const Text(
            'As contas voltam para a primeira pessoa e as carteiras dela '
            'saem.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Excluir'),
            ),
          ],
        ),
      );
      if (ok != true) return;
      if (PersonView.current == person.id) await PersonView.set(null);
      // Her database stays on this device; she leaves this install's list.
      await People.remove(person.id);
    }
    _changed();
  }

  /// Someone else's names and documents, as her statements show them: a Pix
  /// between her own accounts. The main person's are in the Extrato section.
  Future<void> _editDocuments(Person person) async {
    final controller = TextEditingController(
      text: People.documentsOf(person.id).join('\n'),
    );
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Nomes e documentos · ${person.name}'),
        content: TextField(
          controller: controller,
          minLines: 3,
          maxLines: 6,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: 'Nome completo\nNome abreviado\nComeço do CPF',
            helperText: 'Um por linha, como aparecem nos extratos',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Salvar'),
          ),
        ],
      ),
    );
    final text = controller.text;
    controller.dispose();
    if (ok != true) return;
    await People.setDocuments(person.id, text.split('\n'));
    if (mounted) setState(() {});
  }

  /// A menu of the people, [current] checked.
  Widget _peopleMenu({
    required String tooltip,
    required IconData icon,
    required String current,
    required ValueChanged<String> onPick,
  }) => PopupMenuButton<String>(
    tooltip: tooltip,
    icon: Icon(icon),
    onSelected: onPick,
    itemBuilder: (_) => [
      for (final p in People.all)
        CheckedPopupMenuItem(
          value: p.id,
          checked: p.id == current,
          child: Text(p.name),
        ),
    ],
  );

  Widget _viewSwitch() => Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
    child: SegmentedButton<String>(
      showSelectedIcon: false,
      segments: [
        for (final p in People.all)
          ButtonSegment(value: p.id, label: Text(p.name)),
        const ButtonSegment(value: _together, label: Text('Juntos')),
      ],
      selected: {PersonView.current ?? _together},
      onSelectionChanged: (value) async {
        await PersonView.set(value.single == _together ? null : value.single);
        _changed();
      },
    ),
  );

  List<Widget> _person(Person person) {
    final theme = Theme.of(context);
    final connections = [
      for (final c in _connections)
        if (c.accountIds.isNotEmpty && _ownerOf(c) == person.id) c,
    ];
    final loose = [
      for (final a in _accounts.values)
        if (!a.archived &&
            !_connected.contains(a.id) &&
            People.ownerOfAccount(a.id) == person.id)
          a,
    ];
    return [
      ListTile(
        leading: const Icon(Icons.person_outline),
        title: Text(
          person.name,
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
        trailing: People.locked != null
            ? null
            : PopupMenuButton<String>(
                tooltip: 'Opções de ${person.name}',
                onSelected: (choice) => _personMenu(person, choice),
                itemBuilder: (_) => [
                  const PopupMenuItem(value: 'rename', child: Text('Renomear')),
                  if (person.id != People.mainId)
                    const PopupMenuItem(value: 'remove', child: Text('Excluir')),
                ],
              ),
      ),
      if (person.id != People.mainPerson)
        ListTile(
          contentPadding: const EdgeInsets.only(left: 32, right: 16),
          leading: const Icon(Icons.badge_outlined),
          title: const Text('Nomes e documentos'),
          subtitle: Text(
            People.documentsOf(person.id).isEmpty
                ? 'Nenhum'
                : People.documentsOf(person.id).join(' · '),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: const Icon(Icons.edit_outlined),
          onTap: () => _editDocuments(person),
        ),
      if (connections.isEmpty && loose.isEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(72, 0, 16, 8),
          child: Text('Nenhuma conta', style: theme.textTheme.bodySmall),
        ),
      for (final c in connections) _connection(c),
      for (final a in loose)
        ListTile(
          contentPadding: const EdgeInsets.only(left: 32, right: 8),
          leading: const Icon(Icons.account_balance_outlined),
          title: Text(a.displayTitle),
          subtitle: const Text('Sem conexão'),
          trailing: _peopleMenu(
            tooltip: 'Dono',
            icon: Icons.manage_accounts_outlined,
            current: People.ownerOfAccount(a.id),
            onPick: (id) => _moved(OwnerMove.account(a.id, id)),
          ),
        ),
    ];
  }

  static Institution _institution(String bank) {
    final tag = KnownTag.of(bank);
    return tag == null
        ? Institution(bank, null, Colors.blueGrey)
        : Institution.fromTag(tag);
  }

  static String? _status(String status) => switch (status) {
    'LOGIN_ERROR' || 'WAITING_USER_INPUT' => 'Precisa entrar de novo',
    'OUTDATED' => 'Desatualizada',
    _ => null,
  };

  /// "Dia a dia, menos Ações e Fundo".
  String _summary(String bank, Iterable<String> products) {
    final side = DailyBanks.isDaily(bank) ? 'Dia a dia' : 'Investir';
    final against = [
      for (final p in products)
        if (DailyBanks.isException(bank, p)) p,
    ];
    if (against.isEmpty) return side;
    final last = against.removeLast();
    return '$side, menos '
        '${against.isEmpty ? last : '${against.join(', ')} e $last'}';
  }

  Future<void> _daily(Future<void> Function() choice) async {
    await choice();
    await DailyMoney.refreshFromCache();
    if (mounted) setState(() {});
  }

  Widget _side(bool daily, ValueChanged<bool> onChanged) =>
      SegmentedButton<bool>(
        showSelectedIcon: false,
        style: const ButtonStyle(
          visualDensity: VisualDensity(horizontal: -3, vertical: -3),
          textStyle: WidgetStatePropertyAll(TextStyle(fontSize: 12)),
        ),
        segments: const [
          ButtonSegment(value: true, label: Text('Dia a dia')),
          ButtonSegment(value: false, label: Text('Investir')),
        ],
        selected: {daily},
        onSelectionChanged: (value) => onChanged(value.single),
      );

  Widget _connection(DinzoConnection c) {
    final name = c.connectorName ?? 'Conexão sem nome';
    final bank = KnownTag.bankIn(name)?.name ?? name;
    final owner = _ownerOf(c);
    // What this person holds at this bank, by product.
    final products = <String, double>{};
    for (final inv in _positions) {
      if (inv.archived ||
          Institution.of(inv).name != bank ||
          People.ownerOfPosition(inv) != owner) {
        continue;
      }
      final product = productOf(inv);
      products[product] = (products[product] ?? 0) + inv.balance;
    }
    final status = _status(c.status);
    final theme = Theme.of(context);
    // The owner's choices at this bank.
    final key = DailyBanks.keyFor(bank, owner);
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        leading: InstitutionLogo(institution: _institution(bank)),
        title: Row(
          children: [
            Flexible(child: Text(name, overflow: TextOverflow.ellipsis)),
            if (People.isNew(c.id))
              Padding(
                padding: const EdgeInsets.only(left: 8),
                child: Badge(
                  label: const Text('nova'),
                  backgroundColor: theme.colorScheme.primary,
                ),
              ),
          ],
        ),
        subtitle: Text(
          [?status, _summary(key, products.keys)].join(' · '),
        ),
        // A build for one person has no one to give it to.
        trailing: PersonBuild.active
            ? null
            : _peopleMenu(
                tooltip: 'Dono',
                icon: Icons.manage_accounts_outlined,
                current: owner,
                onPick: (id) => _moved(OwnerMove.connection(c.id, id)),
              ),
        shape: const Border(),
        childrenPadding: const EdgeInsets.only(bottom: 8),
        children: [
          ListTile(
            dense: true,
            title: const Text('O banco'),
            trailing: _side(
              DailyBanks.isDaily(key),
              (daily) => _daily(() => DailyBanks.choose(key, daily)),
            ),
          ),
          for (final MapEntry(key: product, value: total) in products.entries)
            ListTile(
              dense: true,
              contentPadding: const EdgeInsets.only(left: 32, right: 16),
              title: Text(product),
              subtitle: Text(getCurrencyValueString(total)),
              trailing: _side(
                DailyBanks.holdsProduct(key, product),
                (daily) => _daily(
                  () => DailyBanks.chooseProduct(key, product, daily),
                ),
              ),
            ),
          if (products.keys.any((p) => DailyBanks.isException(key, p)))
            Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.only(left: 24),
                child: TextButton(
                  onPressed: () => _daily(() => DailyBanks.followBank(key)),
                  child: const Text('Tudo como o banco'),
                ),
              ),
            ),
          for (final id in c.accountIds) ..._account(id),
        ],
      ),
    );
  }

  List<Widget> _account(String id) {
    final account = _accounts[id];
    if (account == null || account.archived) return const [];
    return [
      ListTile(
        dense: true,
        leading: Icon(
          account.isCreditCard
              ? Icons.credit_card_outlined
              : Icons.account_balance_outlined,
        ),
        title: Text(account.displayTitle),
        trailing: account.balance == null
            ? null
            : Text(getCurrencyValueString(account.balance!)),
      ),
      for (final last in account.cardFinals)
        ListTile(
          dense: true,
          contentPadding: const EdgeInsets.only(left: 56, right: 8),
          title: Text('Final $last'),
          subtitle: People.userOfCard(id, last) == People.ownerOfAccount(id)
              ? null
              : Text('Usado por ${People.nameOf(People.userOfCard(id, last))}'),
          trailing: PersonBuild.active
              ? null
              : _peopleMenu(
            tooltip: 'Quem usa',
            icon: Icons.person_search_outlined,
            current: People.userOfCard(id, last),
            onPick: (person) async {
              await People.setCardUser(id, last, person);
              _changed();
            },
          ),
        ),
    ];
  }

  Widget _install() {
    final locked = People.locked;
    return ListTile(
      leading: const Icon(Icons.phone_android_outlined),
      title: const Text('Esta instalação'),
      subtitle: Text(
        locked == null ? 'Todas as pessoas' : 'Só ${People.nameOf(locked)}',
      ),
      trailing: PopupMenuButton<String>(
        tooltip: 'Quem esta instalação mostra',
        onSelected: (choice) async {
          try {
            await OwnerChange.setLock(choice == _together ? null : choice);
          } on StateError catch (e) {
            _say(e.message);
          }
          _changed();
        },
        itemBuilder: (_) => [
          CheckedPopupMenuItem(
            value: _together,
            checked: locked == null,
            child: const Text('Todas as pessoas'),
          ),
          for (final p in People.all)
            CheckedPopupMenuItem(
              value: p.id,
              checked: locked == p.id,
              child: Text('Só ${p.name}'),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final locked = People.locked;
    final people = [
      for (final p in People.all)
        if (locked == null || p.id == locked) p,
    ];
    return Scaffold(
      appBar: AppBar(
        title: const Text('Contas'),
        actions: [
          IconButton(
            tooltip: 'Buscar na Dinzo',
            onPressed: _refreshing ? null : _refresh,
            icon: _refreshing
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.refresh),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          if (PersonView.choosable) _viewSwitch(),
          for (final p in people) ..._person(p),
          if (locked == null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: _newPerson,
                  icon: const Icon(Icons.person_add_alt),
                  label: const Text('Nova pessoa'),
                ),
              ),
            ),
          // Only while it can be chosen: before the first sync.
          if (_lockFree && People.several) _install(),
          const Divider(),
          const ExtratoAccounts(),
        ],
      ),
    );
  }
}
