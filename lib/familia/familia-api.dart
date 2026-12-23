import 'package:aupp/api/api-client.dart';
import 'package:aupp/livros/livros-api.dart';
import 'package:aupp/people/spaces.dart';
import 'package:flutter/painting.dart';

Color? _cor(Object? hex) {
  if (hex is! String || !hex.startsWith('#') || hex.length != 7) return null;
  final v = int.tryParse(hex.substring(1), radix: 16);
  return v == null ? null : Color(0xFF000000 | v);
}

/// Someone of the family (the users who share a space), with the profile's
/// emoji (none: the initial) and color.
class Pessoa {
  const Pessoa({
    required this.usuario,
    required this.nome,
    this.emoji,
    this.cor,
    this.corNome,
    this.espaco,
  });

  final String usuario;
  final String nome;
  final String? emoji;
  final Color? cor;

  /// Her space: her id among the Dinzo people ([People]).
  final String? espaco;

  /// The color the person picked (null: the default one).
  final String? corNome;

  factory Pessoa.fromJson(Map<String, dynamic> j) => Pessoa(
    usuario: j['usuario'] as String,
    nome: j['nome'] as String,
    emoji: j['emoji'] as String?,
    cor: _cor(j['cor']),
    corNome: j['cor_nome'] as String?,
    espaco: j['espaco'] as String?,
  );
}

/// A color the profile offers.
class CorPerfil {
  const CorPerfil({required this.nome, required this.cor});

  final String nome;
  final Color cor;
}

/// Who is logged in, the others, and what the profile offers to pick.
class PessoasFamilia {
  const PessoasFamilia({
    required this.eu,
    required this.outros,
    required this.cores,
    required this.emojis,
  });

  final Pessoa eu;
  final List<Pessoa> outros;
  final List<CorPerfil> cores;
  final List<String> emojis;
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
    this.ocorrencia,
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

  /// The day shown, from [FamiliaApi.ocorrenciasDeLembrete]: [dia] or a
  /// later day of the series ([dias] counts to it).
  final DateTime? ocorrencia;

  /// Only the open day is marked done; a later one of the series is not.
  bool get aberto => ocorrencia == null || ocorrencia == dia;

  DateTime get diaMostrado => ocorrencia ?? dia;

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
    ocorrencia: j['ocorrencia'] == null
        ? null
        : _date(j['ocorrencia'] as String),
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
    this.valor,
  });

  final String id;
  final String nome;
  final bool comprado;
  final double? valor;

  factory ItemCompra.fromJson(Map<String, dynamic> j) => ItemCompra(
    id: j['id'] as String,
    nome: j['nome'] as String,
    comprado: j['comprado'] as bool,
    valor: (j['valor'] as num?)?.toDouble(),
  );
}

/// A shopping list (a tab): the Mercado first, then the family's own.
class ListaCompras {
  const ListaCompras({
    required this.id,
    required this.nome,
    required this.abertos,
    this.dona,
    this.travada = false,
    this.grupo = 0,
  });

  final String id;
  final String nome;

  /// The Mercado (0), everyone's (1), mine (2), someone else's (3): a tab
  /// moves only among its own group.
  final int grupo;

  /// Items not bought yet.
  final int abertos;

  /// Whose list it is, when it is one person's only.
  final Pessoa? dona;

  /// Someone else's: seen, never changed.
  final bool travada;

  factory ListaCompras.fromJson(Map<String, dynamic> j) => ListaCompras(
    id: j['id'] as String,
    nome: j['nome'] as String,
    abertos: j['abertos'] as int,
    dona: j['dona'] == null
        ? null
        : Pessoa.fromJson(j['dona'] as Map<String, dynamic>),
    travada: j['travada'] as bool? ?? false,
    grupo: j['grupo'] as int? ?? 0,
  );
}

/// The sum of the values written in a list's names, and of the ones not
/// bought yet.
class TotalCompras {
  const TotalCompras({required this.todos, required this.falta});

  final double todos;
  final double falta;
}

/// One list's items and every list, for the tabs, and who is asking.
class Compras {
  const Compras({
    required this.itens,
    required this.listas,
    this.eu,
    this.total,
  });

  final List<ItemCompra> itens;
  final List<ListaCompras> listas;
  final Pessoa? eu;

  /// Null: no item has a value.
  final TotalCompras? total;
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
    this.eu,
    required this.outros,
    required this.lembretes,
    required this.humor,
    required this.humores,
    required this.compras,
    required this.comprasMais,
    this.livros,
  });

  /// The name of who is logged in (her profile's, else `usuarios.json`),
  /// for the greeting.
  final String nome;

  /// Who is logged in, with the profile's mark.
  final Pessoa? eu;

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

  /// The Livros card: none without a sync account or with the crosspoint off.
  final CardLivros? livros;

  factory InicioFamilia.fromJson(Map<String, dynamic> j) {
    List<T> list<T>(Object? v, T Function(Map<String, dynamic>) f) => [
      for (final e in (v as List? ?? const [])) f(e as Map<String, dynamic>),
    ];
    final compras = j['compras'] as Map<String, dynamic>? ?? const {};
    final pessoas = j['pessoas'] as Map<String, dynamic>? ?? const {};
    return InicioFamilia(
      nome: pessoas['nome'] as String? ?? '',
      eu: pessoas['perfil'] == null
          ? null
          : Pessoa.fromJson(pessoas['perfil'] as Map<String, dynamic>),
      outros: list(pessoas['outros'], Pessoa.fromJson),
      lembretes: list(j['lembretes'], Lembrete.fromJson),
      humor: list(j['humor'], Humor.fromJson),
      humores: list(j['humores'], OpcaoHumor.fromJson),
      compras: list(compras['itens'], ItemCompra.fromJson),
      comprasMais: (compras['mais'] as num?)?.toInt() ?? 0,
      livros: CardLivros.talvez(j['livros']),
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
      eu: r['eu'] == null
          ? null
          : Pessoa.fromJson(r['eu'] as Map<String, dynamic>),
      total: switch (r['total']) {
        {'todos': final num todos, 'falta': final num falta} => TotalCompras(
          todos: todos.toDouble(),
          falta: falta.toDouble(),
        ),
        _ => null,
      },
    );
  }

  static Future<PessoasFamilia> pessoas() async {
    final r = await _call('familia.pessoas');
    final opcoes = r['opcoes'] as Map<String, dynamic>? ?? const {};
    return PessoasFamilia(
      eu: Pessoa.fromJson(r['perfil'] as Map<String, dynamic>),
      outros: [
        for (final p in r['outros'] as List? ?? const [])
          Pessoa.fromJson(p as Map<String, dynamic>),
      ],
      cores: [
        for (final c in opcoes['cores'] as List? ?? const [])
          CorPerfil(
            nome: (c as Map<String, dynamic>)['nome'] as String,
            cor: _cor(c['hex']) ?? const Color(0xFF808080),
          ),
      ],
      emojis: [for (final e in opcoes['emojis'] as List? ?? const []) '$e'],
    );
  }

  /// The profile of who is logged in: no emoji goes back to the initial.
  static Future<void> definirPerfil({
    String? emoji,
    String? cor,
    String? nome,
  }) => _call('familia.perfil', {'emoji': emoji, 'cor': cor, 'nome': nome});

  static Future<void> adicionarCompra(
    String nome, {
    double? valor,
    String lista = mercado,
  }) => _call('compras.adicionar', {
    'nome': nome,
    'lista': lista,
    if (valor != null) 'valor': valor,
  });

  static Future<void> marcarCompra(String id, bool comprado) =>
      _call('compras.marcar', {'id': id, 'comprado': comprado});

  /// A null [valor] takes it away.
  static Future<void> editarCompra(String id, String nome, double? valor) =>
      _call('compras.editar', {'id': id, 'nome': nome, 'valor': valor});

  /// These lists in this order (mine or everyone's).
  static Future<void> ordenarListas(List<String> ids) =>
      _call('compras.ordenar_listas', {'ids': ids});

  /// The list's items in this order.
  static Future<void> ordenarCompras(
    List<String> ids, {
    String lista = mercado,
  }) => _call('compras.ordenar', {'lista': lista, 'ids': ids});

  static Future<void> apagarCompra(String id) =>
      _call('compras.apagar', {'id': id});

  static Future<void> limparComprados({String lista = mercado}) =>
      _call('compras.limpar', {'lista': lista});

  static Future<void> moverCompra(String id, String lista) =>
      _call('compras.mover', {'id': id, 'lista': lista});

  /// The new list's id (or the one that has that name already).
  static Future<String> novaLista(String nome, {bool soMinha = false}) async =>
      (await _call('compras.nova_lista', {
            'nome': nome,
            'so_minha': soMinha,
          }))['id']
          as String;

  /// Renames it and, with [soMinha], says whether it is only mine.
  static Future<void> renomearLista(String id, String nome, {bool? soMinha}) =>
      _call('compras.renomear_lista', {
        'id': id,
        'nome': nome,
        'so_minha': ?soMinha,
      });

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

  /// Each reminder on each of its days from [de] to [ate], the series'
  /// later days too (the calendar).
  static Future<List<Lembrete>> ocorrenciasDeLembrete(
    DateTime de,
    DateTime ate,
  ) async => [
    for (final l
        in (await _call('lembretes.ocorrencias', {
              'de': _text(de),
              'ate': _text(ate),
            }))['lembretes']
            as List)
      Lembrete.fromJson(l as Map<String, dynamic>),
  ];

  static Future<void> definirHumor(int carinha, String? nota) =>
      _call('humor.definir', {'carinha': carinha, 'nota': nota});
}
