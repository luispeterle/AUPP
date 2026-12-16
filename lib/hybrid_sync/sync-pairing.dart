/// The text of the QR that sets up a device for the sync server: the
/// address, the device's token and the space key, read in one go
/// (`aupp-sync:1?u=...&t=...&k=...`). It carries secrets: shown only on the
/// owner's screen, never saved by the app.
class SyncPairing {
  final String url;
  final String token;
  final String key;

  const SyncPairing(this.url, this.token, this.key);

  static const _prefix = 'aupp-sync:1?';

  static String encode({
    required String url,
    required String token,
    required String key,
  }) =>
      _prefix +
      Uri(queryParameters: {'u': url, 't': token, 'k': key}).query;

  /// Null for anything that is not a pairing, or one without https.
  static SyncPairing? parse(String text) {
    final raw = text.trim();
    if (!raw.startsWith(_prefix)) return null;
    final params = Uri.splitQueryString(raw.substring(_prefix.length));
    final url = params['u'], token = params['t'], key = params['k'];
    if (url == null || token == null || key == null) return null;
    if (!url.startsWith('https://') || token.isEmpty || key.isEmpty) {
      return null;
    }
    return SyncPairing(url, token, key);
  }
}
