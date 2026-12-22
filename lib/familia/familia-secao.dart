import 'package:aupp/components/ocupado.dart';
import 'package:flutter/material.dart';

/// A section of the Início: the title (tappable when [onTitulo] is given),
/// the compact actions on its row, then [child]. Without [titulo] nor
/// [acoes], only [child].
class FamiliaSecao extends StatelessWidget {
  const FamiliaSecao({
    super.key,
    this.titulo,
    this.child,
    this.acoes = const [],
    this.onTitulo,
  });

  final String? titulo;
  final Widget? child;
  final List<Widget> acoes;
  final VoidCallback? onTitulo;

  @override
  Widget build(BuildContext context) {
    final titulo = this.titulo;
    if (titulo == null && acoes.isEmpty) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
        child: child ?? const SizedBox(),
      );
    }
    final texto = Text(
      titulo ?? '',
      style: Theme.of(context).textTheme.titleSmall
          ?.copyWith(fontWeight: FontWeight.w700),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            height: 32,
            child: Row(
              children: [
                Expanded(
                  child: onTitulo == null
                      ? texto
                      : InkWell(
                          onTap: onTitulo,
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: texto,
                          ),
                        ),
                ),
                ...acoes,
              ],
            ),
          ),
          if (child != null) ...[const SizedBox(height: 4), child!],
        ],
      ),
    );
  }
}

/// Runs a change on the server with the screen locked (see [Ocupado]);
/// without the server, says so at the bottom. False also when another change
/// was still running.
Future<bool> mudarNoServidor(
  BuildContext context,
  Future<void> Function() mudar,
) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  try {
    return await Ocupado.rodar(context, () async {
          await mudar();
          return true;
        }) ??
        false;
  } catch (_) {
    messenger?.showSnackBar(
      const SnackBar(content: Text('Sem conexão com o servidor')),
    );
    return false;
  }
}
