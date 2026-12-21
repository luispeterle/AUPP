import 'package:aupp/api/api-client.dart';
import 'package:aupp/familia/familia-api.dart';
import 'package:aupp/familia/perfil.dart';
import 'package:aupp/helpers/records-utility-functions.dart';
import 'package:aupp/people/spaces.dart';
import 'package:flutter/material.dart';

/// A caixinha of this space linked to someone else's: hers, and the total.
class VinculoCaixinha {
  const VinculoCaixinha({
    required this.id,
    required this.pessoa,
    required this.nome,
    required this.saldoDela,
    required this.total,
  });

  /// The wallet here.
  final int id;
  final Pessoa? pessoa;

  /// Her caixinha's name and balance.
  final String nome;
  final double saldoDela;
  final double total;

  factory VinculoCaixinha.fromJson(Map<String, dynamic> j) {
    final outra = j['outra'] as Map<String, dynamic>;
    return VinculoCaixinha(
      id: (j['id'] as num).toInt(),
      pessoa: outra['pessoa'] == null
          ? null
          : Pessoa.fromJson(outra['pessoa'] as Map<String, dynamic>),
      nome: outra['nome'] as String,
      saldoDela: (outra['saldo'] as num).toDouble(),
      total: (j['total'] as num).toDouble(),
    );
  }
}

/// Someone else's caixinha that can be linked to.
class CaixinhaDisponivel {
  const CaixinhaDisponivel({
    required this.espaco,
    required this.id,
    required this.nome,
    required this.pessoa,
  });

  final String espaco;
  final int id;
  final String nome;
  final Pessoa pessoa;

  factory CaixinhaDisponivel.fromJson(Map<String, dynamic> j) =>
      CaixinhaDisponivel(
        espaco: j['espaco'] as String,
        id: (j['id'] as num).toInt(),
        nome: j['nome'] as String,
        pessoa: Pessoa.fromJson(j['pessoa'] as Map<String, dynamic>),
      );
}

/// The caixinhas of this space that can be linked, and the linked ones.
class CaixinhasVinculadas {
  const CaixinhasVinculadas({
    this.vinculaveis = const {},
    this.vinculos = const {},
  });

  final Set<int> vinculaveis;

  /// By the wallet here.
  final Map<int, VinculoCaixinha> vinculos;

  /// Linked caixinhas live on the AUPP API, one person's space at a time:
  /// not in "Juntos" (its wallet ids are moved) nor without the server.
  static bool get disponivel => ApiClient.instance != null && !Spaces.together;

  static Future<Object?> _call(String m, [Map<String, Object?> a = const {}]) {
    final espaco = Spaces.current;
    return ApiClient.instance!.call(espaco, m, {'espaco': espaco, ...a});
  }

  static Future<CaixinhasVinculadas> listar() async {
    if (!disponivel) return const CaixinhasVinculadas();
    final r = await _call('caixinhas.listar') as Map<String, dynamic>;
    return CaixinhasVinculadas(
      vinculaveis: {
        for (final id in r['vinculaveis'] as List) (id as num).toInt(),
      },
      vinculos: {
        for (final v in r['vinculos'] as List)
          (v['id'] as num).toInt(): VinculoCaixinha.fromJson(
            v as Map<String, dynamic>,
          ),
      },
    );
  }

  static Future<List<CaixinhaDisponivel>> disponiveis() async => [
    for (final c in await _call('caixinhas.disponiveis') as List)
      CaixinhaDisponivel.fromJson(c as Map<String, dynamic>),
  ];

  /// Linked, it never stops being linkable (the server says no).
  static Future<void> marcar(int id, bool sim) =>
      _call('caixinhas.vinculavel', {'id': id, 'sim': sim});

  static Future<void> vincular(int id, CaixinhaDisponivel outra) => _call(
    'caixinhas.vincular',
    {'id': id, 'outra_espaco': outra.espaco, 'outra_id': outra.id},
  );
}

/// Under a linked caixinha: her mark, her balance and the two together.
class PillVinculo extends StatelessWidget {
  const PillVinculo({super.key, required this.vinculo});

  final VinculoCaixinha vinculo;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final style = Theme.of(context).textTheme.labelMedium;
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(top: 4),
        padding: const EdgeInsets.fromLTRB(3, 3, 10, 3),
        decoration: BoxDecoration(
          color: cs.secondaryContainer.withValues(alpha: 0.6),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (vinculo.pessoa != null) ...[
              AvatarPessoa(pessoa: vinculo.pessoa!, tamanho: 18),
              const SizedBox(width: 6),
            ],
            Text(formatMoney(vinculo.saldoDela), style: style),
            Text(
              '  ·  juntos ${formatMoney(vinculo.total)}',
              style: style?.copyWith(fontWeight: FontWeight.w700),
            ),
          ],
        ),
      ),
    );
  }
}
