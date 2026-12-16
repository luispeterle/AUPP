import 'package:aupp/services/relay-client.dart';
import 'package:aupp/hybrid_sync/hybrid-sync.dart';
import 'package:aupp/hybrid_sync/hybrid-sync-page.dart';
import 'package:flutter/material.dart';
import 'package:aupp/dinzo/dinzo-sync-service.dart';
import 'package:aupp/investments/brapi-api.dart';

import 'settings-item.dart';

/// "Servidor e integrações" in the settings: the server (or local) and the
/// Dinzo and the quotes, in one place. It blinks while, without a server, a
/// key is missing: without them the app has no bank data or quotes.
class IntegrationsItem extends StatefulWidget {
  const IntegrationsItem({super.key});

  @override
  State<IntegrationsItem> createState() => _IntegrationsItemState();
}

class _IntegrationsItemState extends State<IntegrationsItem>
    with SingleTickerProviderStateMixin {
  late final _blink = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 700),
    lowerBound: 0.25,
  );

  /// With the server the keys live there: nothing is missing here.
  bool get _missingKey =>
      !RelayClient.relaying &&
      (DinzoSyncService.apiKey == null || BrapiApi.key == null);

  void _update() {
    if (_missingKey) {
      if (!_blink.isAnimating) _blink.repeat(reverse: true);
    } else {
      _blink.stop();
      _blink.value = 1;
    }
  }

  @override
  void initState() {
    super.initState();
    _update();
  }

  @override
  void dispose() {
    _blink.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _blink,
      child: SettingsItem(
        icon: Icon(
          HybridSync.signedIn ? Icons.cloud_done_outlined : Icons.cloud_outlined,
          color: Colors.white,
        ),
        iconBackgroundColor: Colors.indigo.shade400,
        title: 'Servidor e integrações',
        subtitle: HybridSync.signedIn
            ? 'Conectado${HybridSync.user == null ? '' : ' como ${HybridSync.user}'}'
            : 'Local: dados e chaves neste aparelho',
        onPressed: () async {
          await Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const HybridSyncPage()),
          );
          if (mounted) setState(_update);
        },
      ),
    );
  }
}
