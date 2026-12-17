import 'package:aupp/services/secrets.dart';
import 'package:aupp/services/service-config.dart';

/// The Cloudflare Worker: what is left of the old sync server. With the
/// home server off, the Dinzo goes through it ("Consultar extrato"); its
/// session comes with the home server's login ([CasaSession]).
class Worker {
  Worker._();

  /// Where its address is kept (the old sync's key, so an install keeps it).
  static const serverKey = 'hybridSyncServer';

  static String? get server {
    final s = ServiceConfig.sharedPreferences?.getString(serverKey);
    return s == null || s.isEmpty ? null : s;
  }

  static bool get signedIn =>
      server != null && Secrets.cached(Secrets.syncToken) != null;
}
