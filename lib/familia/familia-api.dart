import 'package:aupp/api/api-client.dart';
import 'package:aupp/people/spaces.dart';

/// Someone of the family (the users who share a space).
class Pessoa {
  const Pessoa({required this.usuario, required this.nome});

  final String usuario;
  final String nome;

  factory Pessoa.fromJson(Map<String, dynamic> j) =>
      Pessoa(usuario: j['usuario'] as String, nome: j['nome'] as String);
}

DateTime _date(String text) {
  final p = text.split('-').map(int.parse).toList();
  return DateTime(p[0], p[1], p[2]);
}

String _text(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

/// A reminder: of whoever made it; shared, the family sees and edits it.
class Lembrete {
  const Lembrete({
    required this.id,
    required this.titulo,
    required this.dia,
    required this.repetir,
    required this.compartilhado,
    this.meu = true,
    this.donoNome = '',
    this.dias,
    this.dono,
    this.inicio,
  });

  /// Empty for a new one.
  final String id;
  final String titulo;
  final DateTime dia;

  /// `nunca`, `mensal` or `anual`.
  final String repetir;
  final bool compartilhado;
  final bool meu;
  final String donoNome;

  /// Days from today (negative: late), when the server sent it (Início).
  final int? dias;
  final String? dono;
  final DateTime? inicio;

  factory Lembrete.fromJson(Map<String, dynamic> j) => Lembrete(
    id: j['id'] as String,
    titulo: j['titulo'] as String,
    dia: _date(j['dia'] as String),
    repetir: j['repetir'] as String,
    compartilhado: j['compartilhado'] as bool,
    meu: j['meu'] as bool? ?? true,
    donoNome: j['dono_nome'] as String? ?? '',
    dias: (j['dias'] as num?)?.toInt(),
    dono: j['dono'] as String?,
    inicio: j['inicio'] == null ? null : _date(j['inicio'] as String),
  );

  Map<String, Object?> toJson() => {
    if (id.isNotEmpty) 'id': id,
    'titulo': titulo,
    'dia': _text(dia),
    'repetir': repetir,
    'compartilhado': compartilhado,
    if (dono != null) 'dono': dono,
    if (inicio != null) 'inicio': _text(inicio!),
  };
}

class ItemCompra {
  const ItemCompra({
    required this.id,
    required this.nome,
    required this.comprado,
  });

  final String id;
  final String nome;
  final bool comprado;

  factory ItemCompra.fromJson(Map<String, dynamic> j) => ItemCompra(
    id: j['id'] as String,
    nome: j['nome'] as String,
    comprado: j['comprado'] as bool,
  );
}

/// A shopping list (a tab): the Mercado first, then the family's own.
class ListaCompras {
  const ListaCompras({
    required this.id,
    required this.nome,
    required this.abertos,
  });

  final String id;
  final String nome;

  /// Items not bought yet.
  final int abertos;

  factory ListaCompras.fromJson(Map<String, dynamic> j) => ListaCompras(
    id: j['id'] as String,
    nome: j['nome'] as String,
    abertos: j['abertos'] as int,
  );
}

/// One list's items and every list, for the tabs.
class Compras {
  const Compras({required this.itens, required this.listas});

  final List<ItemCompra> itens;
  final List<ListaCompras> listas;
}

/// Today's mood of someone of the family: 1 (sad) to 5 (happy).
class Humor {
  const Humor({
    required this.nome,
    required this.carinha,
    required this.emoji,
    required this.como,
    this.nota,
    required this.meu,
  });

  final String nome;

  /// Which of the [OpcaoHumor]s.
  final int carinha;
  final String emoji;

  /// The mood's name ("Dengosinho").
  final String como;
  final String? nota;
  final bool meu;

  factory Humor.fromJson(Map<String, dynamic> j) => Humor(
    nome: j['nome'] as String,
    carinha: (j['carinha'] as num).toInt(),
    emoji: j['emoji'] as String? ?? '',
    como: j['como'] as String? ?? '',
    nota: j['nota'] as String?,
    meu: j['meu'] as bool,
  );
}

/// A mood to pick, as the server lists them.
class OpcaoHumor {
  const OpcaoHumor({
    required this.carinha,
    required this.emoji,
    required this.nome,
  });

  final int carinha;
  final String emoji;
  final String nome;

  factory OpcaoHumor.fromJson(Map<String, dynamic> j) => OpcaoHumor(
    carinha: (j['carinha'] as num).toInt(),
    emoji: j['emoji'] as String,
    nome: j['nome'] as String,
  );
}

/// What the Início shows of the family, in one request.
class InicioFamilia {
  const InicioFamilia({
    required this.nome,
    required this.outros,
    required this.lembretes,
    required this.humor,
    required this.humores,
    required this.compras,
    required this.comprasMais,
  });

  /// The name of who is logged in (`usuarios.json`), for the greeting.
  final String nome;

  /// The other people of the family (empty: nobody to share with).
  final List<Pessoa> outros;
  final List<Lembrete> lembretes;
  final List<Humor> humor;

  /// The moods to pick from.
  final List<OpcaoHumor> humores;

  /// The first open items of the shopping list.
  final List<ItemCompra> compras;

  /// Bought or not, how many more the list has than [compras] shows.
  final int comprasMais;

  factory InicioFamilia.fromJson(Map<String, dynamic> j) {
    List<T> list<T>(Object? v, T Function(Map<String, dynamic>) f) => [
      for (final e in (v as List? ?? const [])) f(e as Map<String, dynamic>),
    ];
    final compras = j['compras'] as Map<String, dynamic>? ?? const {};
    final pessoas = j['pessoas'] as Map<String, dynamic>? ?? const {};
    return InicioFamilia(
      nome: pessoas['nome'] as String? ?? '',
      outros: list(pessoas['outros'], Pessoa.fromJson),
      lembretes: list(j['lembretes'], Lembrete.fromJson),
      humor: list(j['humor'], Humor.fromJson),
      humores: list(j['humores'], OpcaoHumor.fromJson),
      compras: list(compras['itens'], ItemCompra.fromJson),
      comprasMais: (compras['mais'] as num?)?.toInt() ?? 0,
    );
  }
}

/// The family's reminders, shopping list and mood on the AUPP API. The server
/// keeps them in the family's space whatever space the request names.
class FamiliaApi {
  FamiliaApi._();

  static Future<Map<String, dynamic>> _call(
    String method, [
    Map<String, Object?> args = const {},
  ]) async {
    final r = await ApiClient.instance!.call(Spaces.home, method, args);
    return r is Map<String, dynamic> ? r : const {};
  }

  /// A change to the family's things, from any device.
  static Stream<void> get mudou =>
      ApiClient.changes.where((c) => c.tables.contains('familia'));

  static Future<InicioFamilia> inicio() async =>
      InicioFamilia.fromJson(await _call('familia.inicio'));

  /// The list that is always there: the Início's.
  static const mercado = 'mercado';

  static Future<Compras> listarCompras({String lista = mercado}) async {
    final r = await _call('compras.listar', {'lista': lista});
    return Compras(
      itens: [
        for (final i in r['itens'] as List)
          ItemCompra.fromJson(i as Map<String, dynamic>),
      ],
      listas: [
        for (final l in r['listas'] as List)
          ListaCompras.fromJson(l as Map<String, dynamic>),
      ],
    );
  }

  static Future<void> adicionarCompra(String nome, {String lista = mercado}) =>
      _call('compras.adicionar', {'nome': nome, 'lista': lista});

  static Future<void> marcarCompra(String id, bool comprado) =>
      _call('compras.marcar', {'id': id, 'comprado': comprado});

  static Future<void> apagarCompra(String id) =>
      _call('compras.apagar', {'id': id});

  static Future<void> limparComprados({String lista = mercado}) =>
      _call('compras.limpar', {'lista': lista});

  static Future<void> moverCompra(String id, String lista) =>
      _call('compras.mover', {'id': id, 'lista': lista});

  /// The new list's id (or the one that has that name already).
  static Future<String> novaLista(String nome) async =>
      (await _call('compras.nova_lista', {'nome': nome}))['id'] as String;

  static Future<void> renomearLista(String id, String nome) =>
      _call('compras.renomear_lista', {'id': id, 'nome': nome});

  /// Deletes the list and its items (never the Mercado).
  static Future<void> apagarLista(String id) =>
      _call('compras.apagar_lista', {'id': id});

  static Future<List<Lembrete>> listarLembretes() async => [
    for (final l in (await _call('lembretes.listar'))['lembretes'] as List)
      Lembrete.fromJson(l as Map<String, dynamic>),
  ];

  static Future<String> salvarLembrete(Lembrete l) async =>
      (await _call('lembretes.salvar', l.toJson()))['id'] as String;

  /// Marks it done; returns it as it was, to undo with [salvarLembrete].
  static Future<Lembrete> lembreteFeito(String id) async => Lembrete.fromJson(
    (await _call('lembretes.feito', {'id': id}))['antes']
        as Map<String, dynamic>,
  );

  static Future<void> apagarLembrete(String id) =>
      _call('lembretes.apagar', {'id': id});

  static Future<List<DateTime>> diasDeLembrete(
    DateTime de,
    DateTime ate,
  ) async => [
    for (final d
        in (await _call('lembretes.dias', {
              'de': _text(de),
              'ate': _text(ate),
            }))['dias']
            as List)
      _date(d as String),
  ];

  static Future<void> definirHumor(int carinha, String? nota) =>
      _call('humor.definir', {'carinha': carinha, 'nota': nota});
}
