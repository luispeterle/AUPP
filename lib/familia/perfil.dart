import 'package:aupp/people/people.dart';
import 'package:flutter/material.dart';

import 'familia-api.dart';
import 'familia-secao.dart';

/// Someone's mark: the profile's emoji on its color, or the initial when
/// there is no emoji.
class AvatarPessoa extends StatelessWidget {
  const AvatarPessoa({super.key, required this.pessoa, this.tamanho = 24});

  final Pessoa pessoa;
  final double tamanho;

  @override
  Widget build(BuildContext context) {
    final cor = pessoa.cor ?? Theme.of(context).colorScheme.primary;
    final emoji = pessoa.emoji;
    return Tooltip(
      message: pessoa.nome,
      child: Container(
        width: tamanho,
        height: tamanho,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: emoji == null ? cor : cor.withValues(alpha: 0.22),
          border: emoji == null
              ? null
              : Border.all(color: cor, width: tamanho / 14),
        ),
        child: emoji == null
            ? Text(
                pessoa.nome.isEmpty ? '?' : pessoa.nome.characters.first,
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                  fontSize: tamanho * 0.5,
                  height: 1,
                ),
              )
            : Text(
                emoji,
                style: TextStyle(fontSize: tamanho * 0.55, height: 1),
              ),
      ),
    );
  }
}

/// Edits the profile of who is logged in (mark and name); true when it
/// changed. The name goes to her Dinzo person too, so both read the same.
Future<bool> editarPerfil(BuildContext context) async {
  PessoasFamilia? pessoas;
  if (!await mudarNoServidor(
    context,
    () async => pessoas = await FamiliaApi.pessoas(),
  )) {
    return false;
  }
  if (!context.mounted) return false;
  final escolha = await showDialog<Pessoa>(
    context: context,
    builder: (_) => _Perfil(pessoas: pessoas!),
  );
  if (escolha == null || !context.mounted) return false;
  return mudarNoServidor(context, () async {
    await FamiliaApi.definirPerfil(
      emoji: escolha.emoji,
      cor: escolha.corNome,
      nome: escolha.nome,
    );
    final dinzo = People.all.where((p) => p.id == escolha.espaco).firstOrNull;
    if (dinzo != null && dinzo.name != escolha.nome) {
      await People.rename(dinzo.id, escolha.nome);
    }
  });
}

class _Perfil extends StatefulWidget {
  const _Perfil({required this.pessoas});

  final PessoasFamilia pessoas;

  @override
  State<_Perfil> createState() => _PerfilState();
}

class _PerfilState extends State<_Perfil> {
  late String? _emoji = widget.pessoas.eu.emoji;
  late String? _corNome = widget.pessoas.eu.corNome;
  late final _nome = TextEditingController(text: widget.pessoas.eu.nome);

  @override
  void initState() {
    super.initState();
    _nome.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _nome.dispose();
    super.dispose();
  }

  Pessoa get _atual {
    final eu = widget.pessoas.eu;
    final cor = widget.pessoas.cores.where((c) => c.nome == _corNome);
    final nome = _nome.text.trim();
    return Pessoa(
      usuario: eu.usuario,
      nome: nome.isEmpty ? eu.nome : nome,
      emoji: _emoji,
      cor: cor.isEmpty ? eu.cor : cor.first.cor,
      corNome: _corNome,
      espaco: eu.espaco,
    );
  }

  Widget _opcao({
    required bool escolhida,
    required VoidCallback onTap,
    required Widget child,
    Color? cor,
  }) {
    final theme = Theme.of(context);
    return InkResponse(
      onTap: onTap,
      radius: 22,
      child: Container(
        width: 40,
        height: 40,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color:
              cor ?? (escolhida ? theme.colorScheme.secondaryContainer : null),
          border: escolhida
              ? Border.all(color: theme.colorScheme.onSurface, width: 2)
              : null,
        ),
        child: child,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final outros = widget.pessoas.outros;
    // What another person of the family uses already shows faded.
    final dosOutros = {for (final o in outros) o.emoji};
    return AlertDialog(
      title: Row(
        children: [
          AvatarPessoa(pessoa: _atual, tamanho: 40),
          const SizedBox(width: 12),
          Expanded(
            child: TextField(
              controller: _nome,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(hintText: 'Nome'),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 320,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Wrap(
                spacing: 4,
                runSpacing: 4,
                children: [
                  _opcao(
                    escolhida: _emoji == null,
                    onTap: () => setState(() => _emoji = null),
                    child: Text(
                      _atual.nome.isEmpty ? '?' : _atual.nome.characters.first,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  for (final e in widget.pessoas.emojis)
                    Opacity(
                      opacity: dosOutros.contains(e) ? 0.3 : 1,
                      child: _opcao(
                        escolhida: _emoji == e,
                        onTap: () => setState(() => _emoji = e),
                        child: Text(e, style: const TextStyle(fontSize: 22)),
                      ),
                    ),
                ],
              ),
              const Divider(height: 24),
              Wrap(
                spacing: 4,
                runSpacing: 4,
                children: [
                  for (final c in widget.pessoas.cores)
                    _opcao(
                      escolhida: _atual.cor == c.cor,
                      cor: c.cor,
                      onTap: () => setState(() => _corNome = c.nome),
                      child: const SizedBox.shrink(),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancelar'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, _atual),
          child: const Text('Salvar'),
        ),
      ],
    );
  }
}
