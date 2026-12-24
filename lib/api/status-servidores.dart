import 'dart:convert';

import 'package:aupp/api/api-session.dart';
import 'package:aupp/api/worker.dart';
import 'package:aupp/services/secrets.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

enum Nivel { ok, aviso, erro }

/// Uma linha do status: o aparelho, a Cloudflare, o Worker ou um serviço.
class StatusLinha {
  const StatusLinha(this.nome, this.nivel, this.texto);

  final String nome;
  final Nivel nivel;
  final String texto;
}

/// O status, só quando pedido. O aparelho tem internet se alguém respondeu;
/// da Cloudflare, só o que ela diz não estar funcionando (os incidentes); o
/// Worker pelo `/v1/health`, sem login; cada serviço do PC (AUPP, loja,
/// livros) pelo Worker (`GET /v1/status`, que confere de dentro da Cloudflare
/// e diz onde parou) e, sem o login dele, o AUPP direto do aparelho.
class StatusServidores {
  const StatusServidores({required this.resumo, this.linhas = const []});

  final String resumo;
  final List<StatusLinha> linhas;

  static const _espera = Duration(seconds: 15);
  static final _paginaCloudflare = Uri.parse(
    'https://www.cloudflarestatus.com/api/v2/summary.json',
  );

  static Future<StatusServidores> conferir({http.Client? client}) async {
    final c = client ?? http.Client();
    try {
      final worker = Worker.server;
      final aupp = ApiSession.server;
      final (cloudflare, workerNoAr, status, auppNoAr) = await (
        _cloudflare(c),
        worker == null
            ? Future.value(false)
            : _noAr(c, Uri.parse('$worker/v1/health')),
        _status(c),
        aupp == null
            ? Future.value(false)
            : _noAr(c, Uri.parse(aupp).replace(path: '/v1/health')),
      ).wait;
      final aparelho = cloudflare != null || workerNoAr || auppNoAr;
      final temLogin = Secrets.cached(Secrets.workerToken) != null;
      final linhas = [
        StatusLinha(
          'Aparelho',
          aparelho ? Nivel.ok : Nivel.erro,
          aparelho ? 'Com internet' : 'Sem internet',
        ),
        cloudflare ??
            const StatusLinha('Cloudflare', Nivel.erro, 'Não respondeu'),
        // Sem o endereço (nunca entrou nele), não se sabe nem onde perguntar.
        worker == null
            ? const StatusLinha('Worker', Nivel.aviso, 'Sem login')
            : !workerNoAr
            ? const StatusLinha('Worker', Nivel.erro, 'Não respondeu')
            : status != null
            ? const StatusLinha('Worker', Nivel.ok, 'No ar')
            : StatusLinha(
                'Worker',
                Nivel.aviso,
                temLogin ? 'No ar, login vencido' : 'No ar, sem login',
              ),
        if (status != null)
          ...status.$2
        else if (aupp != null)
          StatusLinha(
            'AUPP',
            auppNoAr ? Nivel.ok : Nivel.erro,
            auppNoAr ? 'No ar' : 'Não respondeu',
          ),
      ];
      final resumo =
          status?.$1 ??
          (!aparelho
              ? 'Aparelho sem internet'
              : worker == null
              ? 'Sem login no Worker'
              : !workerNoAr
              ? 'O Worker não respondeu'
              : temLogin
              ? 'Login do Worker vencido'
              : 'Sem login no Worker');
      return StatusServidores(resumo: resumo, linhas: linhas);
    } finally {
      if (client == null) c.close();
    }
  }

  static Future<bool> _noAr(http.Client c, Uri url) async {
    try {
      final r = await c.get(url).timeout(_espera);
      return r.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  /// Só os incidentes abertos: a página fala da rede do mundo todo, e algum
  /// datacenter está sempre em manutenção.
  static Future<StatusLinha?> _cloudflare(http.Client c) async {
    try {
      final r = await c.get(_paginaCloudflare).timeout(_espera);
      if (r.statusCode != 200) return null;
      final body = jsonDecode(utf8.decode(r.bodyBytes)) as Map;
      final incidentes = (body['incidents'] as List? ?? const []).cast<Map>();
      if (incidentes.isEmpty) {
        return const StatusLinha('Cloudflare', Nivel.ok, 'Tudo ok');
      }
      final grave = incidentes.any(
        (i) => i['impact'] == 'major' || i['impact'] == 'critical',
      );
      return StatusLinha(
        'Cloudflare',
        grave ? Nivel.erro : Nivel.aviso,
        incidentes.map((i) => '${i['name']}').join('\n'),
      );
    } catch (_) {
      return null;
    }
  }

  static Future<(String, List<StatusLinha>)?> _status(http.Client c) async {
    final server = Worker.server;
    final token = Secrets.cached(Secrets.workerToken);
    if (server == null || token == null) return null;
    try {
      final r = await c
          .get(
            Uri.parse('$server/v1/status'),
            headers: {'Authorization': 'Bearer $token'},
          )
          .timeout(_espera);
      if (r.statusCode != 200) return null;
      final body = jsonDecode(utf8.decode(r.bodyBytes)) as Map;
      final alvos = [
        for (final a in body['alvos'] as List)
          StatusLinha(
            '${a['nome']}',
            a['ok'] == true ? Nivel.ok : Nivel.erro,
            '${a['texto']}',
          ),
      ];
      return ('${body['resumo']}', alvos);
    } catch (_) {
      return null;
    }
  }
}

/// Abre o status numa folha; ele confere ao abrir e no botão.
Future<void> mostrarStatusServidores(BuildContext context) =>
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (_) => const StatusServidoresSheet(),
    );

class StatusServidoresSheet extends StatefulWidget {
  const StatusServidoresSheet({super.key, this.conferir});

  /// Por padrão [StatusServidores.conferir].
  final Future<StatusServidores> Function()? conferir;

  @override
  State<StatusServidoresSheet> createState() => _StatusServidoresSheetState();
}

class _StatusServidoresSheetState extends State<StatusServidoresSheet> {
  late Future<StatusServidores> _status = _conferir();

  Future<StatusServidores> _conferir() =>
      (widget.conferir ?? StatusServidores.conferir)();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      child: FutureBuilder<StatusServidores>(
        future: _status,
        builder: (context, snap) {
          final s = snap.data;
          final conferindo = snap.connectionState != ConnectionState.done;
          Widget linha(StatusLinha l) {
            final (icone, cor) = switch (l.nivel) {
              Nivel.ok => (Icons.check_circle, Colors.green),
              Nivel.aviso => (Icons.warning_amber, Colors.amber.shade700),
              Nivel.erro => (Icons.error, theme.colorScheme.error),
            };
            final longo = l.texto.length > 28 || l.texto.contains('\n');
            return ListTile(
              dense: true,
              leading: Icon(icone, color: cor),
              title: Text(l.nome),
              subtitle: longo ? Text(l.texto) : null,
              trailing: longo
                  ? null
                  : Text(l.texto, style: theme.textTheme.bodyMedium),
            );
          }

          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 12, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        conferindo ? 'Conferindo…' : s?.resumo ?? '',
                        style: theme.textTheme.titleMedium,
                      ),
                    ),
                    IconButton(
                      tooltip: 'Conferir de novo',
                      icon: const Icon(Icons.refresh),
                      onPressed: conferindo
                          ? null
                          : () => setState(() {
                              _status = _conferir();
                            }),
                    ),
                  ],
                ),
              ),
              if (conferindo)
                const Padding(
                  padding: EdgeInsets.all(24),
                  child: CircularProgressIndicator(),
                )
              else if (s != null)
                for (final l in s.linhas) linha(l),
              const SizedBox(height: 8),
            ],
          );
        },
      ),
    );
  }
}
