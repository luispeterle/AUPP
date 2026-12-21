import 'package:aupp/components/ocupado.dart';
import 'package:aupp/accounts/money-accounts.dart';
import 'package:aupp/components/known-tags.dart';
import 'package:aupp/dinzo/dinzo-sync-service.dart';
import 'package:aupp/fiscal/fiscal-page.dart';
import 'package:aupp/services/service-config.dart';
import 'package:flutter/material.dart';

/// What the Extrato shows, for the accounts page ([AccountsPage]): every
/// bank the records have, whether it is shown, which company it belongs to
/// (none: personal), and the names and documents of the main person and of
/// each company (how the Dinzo sync tells money between own accounts). The
/// page shows each bank once: in its connection's card, else under the main
/// person or under its company.
class ExtratoContas extends ChangeNotifier {
  /// Every bank account the records have, by catalogue name.
  List<String> banks = [];
  List<Company> companies = [];

  /// The main person's names and documents (the companies keep their own).
  List<String> personalIds = [];
  bool loaded = false;

  Future<void> load() async {
    final tags = await ServiceConfig.database.getAllTags();
    final all = <String>{
      for (final tag in tags)
        if (KnownTag.of(tag)?.kind == KnownTagKind.bank) KnownTag.of(tag)!.name,
    };
    final found = MoneyAccounts.companies(known: all);
    for (final company in found) {
      all.addAll(company.banks);
    }
    final allIds = DinzoSyncService.loadConfig().selfIdentifiers;
    personalIds = MoneyAccounts.personalIds(allIds, found);
    banks = all.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    companies = found;
    loaded = true;
    notifyListeners();
  }

  /// The bank of the records with this name ([bank] as a connection names
  /// it), or null.
  String? bankNamed(String bank) {
    final low = bank.toLowerCase();
    return banks.where((b) => b.toLowerCase() == low).firstOrNull;
  }

  /// The personal banks, "Sem banco" last.
  List<String> get personal => [
    for (final bank in banks)
      if (MoneyAccounts.companyOf(bank, companies) == null) bank,
    MoneyAccounts.noBank,
  ];

  /// Saves the companies, and every name and document into the Dinzo
  /// config the sync reads.
  Future<void> _save(BuildContext context) async {
    if (!context.mounted) return;
    await Ocupado.rodar(context, () async {
      await MoneyAccounts.saveCompanies(companies);
      final config = DinzoSyncService.loadConfig();
      config.selfIdentifiers = MoneyAccounts.allIds(personalIds, companies);
      await DinzoSyncService.saveConfig(config);
    });
    notifyListeners();
  }

  Future<void> setShown(
    BuildContext context,
    Iterable<String> banks,
    bool shown,
  ) async {
    await Ocupado.rodar(context, () => MoneyAccounts.setHidden(banks, !shown));
    notifyListeners();
  }

  Future<void> editIds(
    BuildContext context,
    String group,
    List<String> ids,
  ) async {
    final controller = TextEditingController(text: ids.join('\n'));
    final isPerson = identical(ids, personalIds);
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Nomes e documentos · $group'),
        content: SingleChildScrollView(
          child: TextField(
            controller: controller,
            minLines: 4,
            maxLines: 8,
            autofocus: true,
            decoration: InputDecoration(
              hintText: isPerson
                  ? 'Maria Souza Lima\nMaria Lima\n123.456.789'
                  : 'Padaria Exemplo Ltda\n12.345.678/0001-90\n12.345.678',
              helperText:
                  'Um por linha, como aparecem nos extratos'
                  '${isPerson ? ': seu nome completo e abreviado e o começo '
                            'do CPF' : ': a razão social e o CNPJ'}. Um Pix '
                  'entre contas suas com esses textos entra marcado "Entre '
                  'contas" e só aparece quando um dos lados está desligado. '
                  'Nome precisa abrir o nome ("Maria Lima" não pega "Ana '
                  'Maria Lima"); CPF/CNPJ vale em qualquer lugar.',
              helperMaxLines: 8,
              border: const OutlineInputBorder(),
            ),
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
    if (ok != true || !context.mounted) return;
    ids
      ..clear()
      ..addAll(
        text.split('\n').map((s) => s.trim()).where((s) => s.isNotEmpty),
      );
    await _save(context);
  }

  Future<String?> _askName(
    BuildContext context,
    String title, {
    String initial = '',
  }) {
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

  Future<void> newCompany(BuildContext context, {String? withBank}) async {
    final name = (await _askName(context, 'Nova empresa'))?.trim();
    if (name == null || name.isEmpty || !context.mounted) return;
    companies.add(Company(name, [?withBank]));
    if (withBank != null) _removeFromOthers(withBank, keep: companies.last);
    await _save(context);
  }

  void _removeFromOthers(String bank, {Company? keep}) {
    for (final company in companies) {
      if (identical(company, keep)) continue;
      company.banks.removeWhere((b) => b.toLowerCase() == bank.toLowerCase());
    }
  }

  Future<void> openTaxes(BuildContext context, Company company) async {
    // The taxes keep their own copy of the companies: save this one first.
    await Ocupado.rodar(context, () => MoneyAccounts.saveCompanies(companies));
    if (!context.mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => FiscalPage(companyName: company.name)),
    );
    await load();
  }

  Future<void> companyMenu(BuildContext context, Company company) async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('Renomear'),
              onTap: () => Navigator.pop(context, 'rename'),
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: const Text('Excluir empresa'),
              subtitle: const Text('As contas dela voltam para Pessoal'),
              onTap: () => Navigator.pop(context, 'delete'),
            ),
          ],
        ),
      ),
    );
    if (!context.mounted) return;
    if (choice == 'rename') {
      final name = (await _askName(
        context,
        'Renomear empresa',
        initial: company.name,
      ))?.trim();
      if (name == null || name.isEmpty || !context.mounted) return;
      company.name = name;
      await _save(context);
    } else if (choice == 'delete') {
      companies.remove(company);
      personalIds.addAll(company.ids);
      await _save(context);
    }
  }

  Future<void> moveMenu(BuildContext context, String bank) async {
    final current = MoneyAccounts.companyOf(bank, companies);
    final choice = await showModalBottomSheet<Object>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
              child: Text(
                'Mover $bank para',
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            ListTile(
              leading: const Icon(Icons.person_outline),
              title: const Text('Pessoal'),
              selected: current == null,
              onTap: () => Navigator.pop(context, 'pessoal'),
            ),
            for (final company in companies)
              ListTile(
                leading: const Icon(Icons.business_outlined),
                title: Text(company.name),
                selected: identical(company, current),
                onTap: () => Navigator.pop(context, company),
              ),
            ListTile(
              leading: const Icon(Icons.add),
              title: const Text('Nova empresa…'),
              onTap: () => Navigator.pop(context, 'nova'),
            ),
          ],
        ),
      ),
    );
    if (choice == null || !context.mounted) return;
    if (choice == 'nova') return newCompany(context, withBank: bank);
    if (choice == 'pessoal') {
      _removeFromOthers(bank);
    } else if (choice is Company && !identical(choice, current)) {
      _removeFromOthers(bank, keep: choice);
      choice.banks.add(bank);
    }
    await _save(context);
  }
}

/// The names and documents row of a group (the main person or a company).
class ExtratoIds extends StatelessWidget {
  const ExtratoIds({
    super.key,
    required this.contas,
    required this.group,
    required this.ids,
  });

  final ExtratoContas contas;
  final String group;
  final List<String> ids;

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: const EdgeInsets.only(left: 32, right: 16),
    leading: const Icon(Icons.badge_outlined),
    title: const Text('Nomes e documentos'),
    subtitle: Text(
      ids.isEmpty
          ? 'Nenhum: Pix entre suas contas não é reconhecido'
          : ids.join(' · '),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    ),
    trailing: const Icon(Icons.edit_outlined),
    onTap: () => contas.editIds(context, group, ids),
  );
}

/// A bank's place in the Extrato: shown or not, and to which company it
/// belongs. [title] null: the row of a connection's card ("No Extrato").
class ExtratoBanco extends StatelessWidget {
  const ExtratoBanco({
    super.key,
    required this.contas,
    required this.bank,
    this.title,
    this.dense = false,
  });

  final ExtratoContas contas;
  final String bank;
  final Widget? title;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final known = KnownTag.of(bank);
    final isNoBank = bank == MoneyAccounts.noBank;
    final company = MoneyAccounts.companyOf(bank, contas.companies);
    return ListTile(
      dense: dense,
      contentPadding: const EdgeInsets.only(left: 32, right: 16),
      leading: title == null
          ? const Icon(Icons.receipt_long_outlined)
          : isNoBank || known == null
          ? const Icon(Icons.payments_outlined)
          : BankMark(known, size: 28),
      title: title ?? const Text('No Extrato'),
      subtitle: isNoBank
          ? const Text('Dinheiro, caixinhas e lançamentos à mão')
          : company == null
          ? null
          : Text(company.name),
      onLongPress: isNoBank ? null : () => contas.moveMenu(context, bank),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!isNoBank)
            IconButton(
              icon: const Icon(Icons.drive_file_move_outline),
              tooltip: 'Mover para outra empresa',
              onPressed: () => contas.moveMenu(context, bank),
            ),
          Switch(
            value: !MoneyAccounts.isHidden(bank),
            onChanged: (v) => contas.setShown(context, [bank], v),
          ),
        ],
      ),
    );
  }
}

/// The companies, each with its Extrato switch, names and documents and the
/// banks no connection card shows ([inCards]), then "Nova empresa".
class ExtratoEmpresas extends StatelessWidget {
  const ExtratoEmpresas({
    super.key,
    required this.contas,
    required this.inCards,
  });

  final ExtratoContas contas;

  /// The banks (lowercase) a connection card of the page already shows.
  final Set<String> inCards;

  @override
  Widget build(BuildContext context) {
    if (!contas.loaded) {
      return const Padding(
        padding: EdgeInsets.all(32),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final company in contas.companies) ..._company(context, company),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => contas.newCompany(context),
              icon: const Icon(Icons.add),
              label: const Text('Nova empresa'),
            ),
          ),
        ),
      ],
    );
  }

  List<Widget> _company(BuildContext context, Company company) {
    final banks = company.banks;
    final anyShown = banks.any((b) => !MoneyAccounts.isHidden(b));
    return [
      const Divider(height: 8),
      ListTile(
        leading: const Icon(Icons.business_outlined),
        title: Text(
          company.name,
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
        subtitle: const Text('Impostos, notas e Fator R'),
        onTap: () => contas.openTaxes(context, company),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              icon: const Icon(Icons.more_vert),
              tooltip: 'Opções da empresa',
              onPressed: () => contas.companyMenu(context, company),
            ),
            Switch(
              value: banks.isNotEmpty && anyShown,
              onChanged: banks.isEmpty
                  ? null
                  : (v) => contas.setShown(context, banks, v),
            ),
          ],
        ),
      ),
      ExtratoIds(contas: contas, group: company.name, ids: company.ids),
      if (banks.isEmpty)
        const Padding(
          padding: EdgeInsets.fromLTRB(72, 0, 24, 8),
          child: Text('Nenhuma conta. Mova uma conta para cá.'),
        ),
      for (final bank in banks)
        if (!inCards.contains(bank.toLowerCase()))
          ExtratoBanco(contas: contas, bank: bank, title: Text(bank)),
    ];
  }
}
