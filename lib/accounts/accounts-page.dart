import 'package:aupp/dinzo/pergunta-sincronizar.dart';
import 'package:aupp/components/ocupado.dart';
import 'package:aupp/api/api-client.dart';
import 'package:aupp/services/database/reload-on-data-change.dart';

import 'dart:async';

import 'package:aupp/familia/familia-api.dart';
import 'package:aupp/familia/perfil.dart';
import 'package:aupp/people/spaces.dart';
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
import 'package:aupp/people/owner-move.dart';
import 'package:aupp/people/people.dart';
import 'package:aupp/people/person-view.dart';
import 'package:aupp/services/logger.dart';
import 'package:flutter/material.dart';

/// The people, each with the family profile's mark, the Dinzo connections of
/// each one (whose a connection is, what each bank holds as everyday money,
/// who uses each card, whether the Extrato shows it), what this install
/// shows, and the companies. Each bank shows once: in its connection's card,
/// else under the main person or its company. Opened from the person button
/// and from the Dinzo settings.
class AccountsPage extends StatefulWidget {
  const AccountsPage({super.key});

  static Future<void> open(BuildContext context) => Navigator.push(
    context,
    MaterialPageRoute(builder: (_) => const AccountsPage()),
  );

  @override
  State<AccountsPage> createState() => _AccountsPageState();
}

class _AccountsPageState extends State<AccountsPage>
    with ReloadOnDataChange<AccountsPage> {
  @override
  Future<void> reloadData() async {
    await _load();
    await _extrato.load();
  }

  static final _logger = Logger.withClass(AccountsPage);
  static const _together = '*';

  List<DinzoConnection> _connections = const [];
  Map<String, DinzoAccount> _accounts = const {};
  List<DinzoInvestment> _positions = const [];
  bool _refreshing = false;

  final _extrato = ExtratoContas();

  /// The family's profiles by space (a person's id), and who is logged in.
  Map<String, Pessoa> _perfis = const {};
  String? _eu;
  StreamSubscription<void>? _familiaMudou;

  /// The owner's install (it holds the main person's space): people and
  /// owners are managed here, nowhere else.
  static bool get _owner => Spaces.here.contains(People.mainId);

  @override
  void initState() {
    super.initState();
    _extrato.addListener(_extratoMudou);
    _load();
    _extrato.load();
    if (ApiClient.instance != null) {
      _familiaMudou = FamiliaApi.mudou.listen((_) => _loadPerfis());
      _loadPerfis();
    }
  }

  @override
  void dispose() {
    _familiaMudou?.cancel();
    _extrato
      ..removeListener(_extratoMudou)
      ..dispose();
    super.dispose();
  }

  void _extratoMudou() {
    if (mounted) setState(() {});
  }

  Future<void> _loadPerfis() async {
    try {
      final f = await FamiliaApi.pessoas();
      if (!mounted) return;
      setState(() {
        _eu = f.eu.usuario;
        _perfis = {
          for (final p in [f.eu, ...f.outros])
            if (p.espaco != null) p.espaco!: p,
        };
      });
    } catch (e, st) {
      _logger.handle(e, st, 'Failed to load the family profiles');
    }
  }

  /// The profile of who is logged in edits her mark and her name.
  bool _meu(Person person) => _perfis[person.id]?.usuario == _eu && _eu != null;

  Future<void> _perfil() async {
    if (await editarPerfil(context)) {
      await _loadPerfis();
      _changed();
    }
  }

  Future<void> _load() async {
    final connections = ConnectionsCache.last.isEmpty
        ? await ConnectionsCache.load()
        : ConnectionsCache.last;
    final dashboard = DashboardCache.last ?? await DashboardCache.load();
    final investments = await InvestmentsCache.load();
    if (!mounted) return;
    setState(() {
      _connections = connections;
      _accounts = {
        for (final raw in dashboard?.accounts ?? const <Map<String, dynamic>>[])
          raw['id'] as String: DinzoAccount.fromJson(raw),
      };
      _positions = investments?.investments ?? const [];
    });
  }

  Future<void> _refresh() async {
    if (ApiClient.instance != null) {
      setState(() => _refreshing = true);
      try {
        await DashboardCache.refresh();
        await _load();
      } catch (e, st) {
        _logger.handle(e, st, 'Failed to refresh the connections');
        _say('Não consegui buscar na Dinzo: $e');
      } finally {
        if (mounted) setState(() => _refreshing = false);
      }
      return;
    }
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

  Set<String> get _connected => {for (final c in _connections) ...c.accountIds};

  Future<void> _moved(Future<int> Function() change) async {
    final moved = await Ocupado.rodar(context, change);
    if (moved == null) return;
    _say(moved == 1 ? '1 lançamento movido' : '$moved lançamentos movidos');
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
    if (name == null || name.isEmpty || !mounted) return;
    await Ocupado.rodar(context, () => People.add(name));
    _changed();
  }

  Future<void> _personMenu(Person person, String choice) async {
    if (choice == 'rename' && _meu(person)) {
      await _perfil();
      return;
    }
    if (choice == 'rename') {
      final name = (await _askName('Renomear', initial: person.name))?.trim();
      if (name == null || name.isEmpty || !mounted) return;
      await Ocupado.rodar(context, () => People.rename(person.id, name));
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
      if (ok != true || !mounted) return;
      await Ocupado.rodar(context, () async {
        if (PersonView.current == person.id) await PersonView.set(null);
        // Her database stays on this device; she leaves this install's list.
        await People.remove(person.id);
      });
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
    if (ok != true || !mounted) return;
    await Ocupado.rodar(
      context,
      () => People.setDocuments(person.id, text.split('\n')),
    );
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
    final perfil = _perfis[person.id];
    final main = person.id == People.mainPerson;
    return [
      ListTile(
        leading: perfil == null
            ? const Icon(Icons.person_outline)
            : AvatarPessoa(pessoa: perfil, tamanho: 32),
        onTap: _meu(person) ? _perfil : null,
        title: Text(
          person.name,
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
        trailing: !_owner
            ? null
            : PopupMenuButton<String>(
                tooltip: 'Opções de ${person.name}',
                onSelected: (choice) => _personMenu(person, choice),
                itemBuilder: (_) => [
                  const PopupMenuItem(value: 'rename', child: Text('Renomear')),
                  if (person.id != People.mainId)
                    const PopupMenuItem(
                      value: 'remove',
                      child: Text('Excluir'),
                    ),
                ],
              ),
      ),
      if (main)
        ExtratoIds(
          contas: _extrato,
          group: person.name,
          ids: _extrato.personalIds,
        )
      else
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
      if (connections.isEmpty && loose.isEmpty && !main)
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
            onPick: (id) => _moved(() => OwnerMove.account(a.id, id)),
          ),
        ),
      if (main) ..._personalBanks(),
    ];
  }

  /// The Extrato's bank of a connection's card, when the card is the main
  /// person's (the Extrato is hers).
  String? _extratoBank(DinzoConnection c) {
    if (_ownerOf(c) != People.mainPerson) return null;
    final name = c.connectorName ?? '';
    return _extrato.bankNamed(KnownTag.bankIn(name)?.name ?? name);
  }

  /// The banks (lowercase) the connection cards already show.
  Set<String> get _inCards => {
    for (final c in _connections)
      if (c.accountIds.isNotEmpty) ?_extratoBank(c)?.toLowerCase(),
  };

  /// The main person's banks no card shows, and "Sem banco".
  List<Widget> _personalBanks() {
    final inCards = _inCards;
    return [
      for (final bank in _extrato.personal)
        if (!inCards.contains(bank.toLowerCase()))
          ExtratoBanco(
            contas: _extrato,
            bank: bank,
            title: Text(bank == MoneyAccounts.noBank ? 'Sem banco' : bank),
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
    final extrato = _extratoBank(c);
    final fora = extrato != null && MoneyAccounts.isHidden(extrato);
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
          [
            ?status,
            _summary(key, products.keys),
            if (fora) 'Fora do Extrato',
          ].join(' · '),
        ),
        // An install of one person has no one to give it to.
        trailing: !_owner
            ? null
            : _peopleMenu(
                tooltip: 'Dono',
                icon: Icons.manage_accounts_outlined,
                current: owner,
                onPick: (id) => _moved(() => OwnerMove.connection(c.id, id)),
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
          if (extrato != null)
            ExtratoBanco(contas: _extrato, bank: extrato, dense: true),
          for (final MapEntry(key: product, value: total) in products.entries)
            ListTile(
              dense: true,
              contentPadding: const EdgeInsets.only(left: 32, right: 16),
              title: Text(product),
              subtitle: Text(getCurrencyValueString(total)),
              trailing: _side(
                DailyBanks.holdsProduct(key, product),
                (daily) =>
                    _daily(() => DailyBanks.chooseProduct(key, product, daily)),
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
          trailing: !_owner
              ? null
              : _peopleMenu(
                  tooltip: 'Quem usa',
                  icon: Icons.person_search_outlined,
                  current: People.userOfCard(id, last),
                  onPick: (person) async {
                    await Ocupado.rodar(
                      context,
                      () => People.setCardUser(id, last, person),
                    );
                    _changed();
                  },
                ),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final people = [
      for (final p in People.all)
        if (Spaces.here.contains(p.id)) p,
    ];
    return Scaffold(
      appBar: AppBar(
        title: const Text('Contas'),
        actions: [
          IconButton(
            tooltip: 'Buscar na Dinzo',
            onPressed: _refreshing
                ? null
                : () => sincronizarPerguntando(context, rapido: _refresh),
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
          if (_owner)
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
          // Without the main person's section, her banks and names go here.
          if (!people.any((p) => p.id == People.mainPerson) &&
              _extrato.loaded) ...[
            const Divider(),
            ExtratoIds(
              contas: _extrato,
              group: 'Pessoal',
              ids: _extrato.personalIds,
            ),
            ..._personalBanks(),
          ],
          const Divider(),
          ExtratoEmpresas(contas: _extrato, inCards: _inCards),
        ],
      ),
    );
  }
}
