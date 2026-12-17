import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:aupp/api/pbkdf2.dart';
import 'package:pointycastle/export.dart';

/// What a person's password becomes on her device. One slow derivation
/// (PBKDF2-SHA256, [iterations], salt from the user name) gives a master
/// key; from it, by HMAC, the login key ([auth], sent to the server, which
/// keeps only its SHA-256) and the key that opens each space's key ([wrap],
/// which never leaves the device). Knowing [auth] tells nothing of [wrap].
/// Pure Dart: the tool that makes the users uses it too.
class LoginKeys {
  LoginKeys._();

  static const iterations = 600000;

  static ({String auth, Uint8List wrap}) derive(
    String user,
    String password, {
    int iterations = LoginKeys.iterations,
  }) {
    final salt = utf8.encode('aupp-login:${user.trim().toLowerCase()}');
    final master = pbkdf2Sha256(
      Uint8List.fromList(utf8.encode(password)),
      Uint8List.fromList(salt),
      iterations,
      32,
    );
    Uint8List label(String name) {
      final mac = HMac(SHA256Digest(), 64)..init(KeyParameter(master));
      return mac.process(Uint8List.fromList(utf8.encode(name)));
    }

    return (auth: base64Url.encode(label('auth')), wrap: label('wrap'));
  }

  /// [spaceKey] sealed with [wrap] (AES-256-GCM, bound to [user] and
  /// [space]: it opens as that space's key only): nonce and text, base64.
  static String wrapSpaceKey(
    Uint8List wrap,
    String spaceKey, {
    required String user,
    required String space,
  }) {
    final random = Random.secure();
    final nonce = Uint8List.fromList(
      List.generate(12, (_) => random.nextInt(256)),
    );
    final sealed = _cipher(
      true,
      wrap,
      nonce,
      _bound(user, space),
    ).process(Uint8List.fromList(utf8.encode(spaceKey)));
    return base64Encode([...nonce, ...sealed]);
  }

  /// Throws when [wrap] is not the one that sealed it, or it was sealed for
  /// another user or space.
  static String unwrapSpaceKey(
    Uint8List wrap,
    String wrapped, {
    required String user,
    required String space,
  }) {
    final bytes = base64Decode(wrapped);
    final nonce = Uint8List.sublistView(bytes, 0, 12);
    final sealed = Uint8List.sublistView(bytes, 12);
    return utf8.decode(
      _cipher(false, wrap, nonce, _bound(user, space)).process(sealed),
    );
  }

  static Uint8List _bound(String user, String space) => Uint8List.fromList(
    utf8.encode('aupp-chave:${user.trim().toLowerCase()}:$space'),
  );

  static GCMBlockCipher _cipher(
    bool encrypt,
    Uint8List key,
    Uint8List nonce,
    Uint8List bound,
  ) =>
      GCMBlockCipher(AESEngine())
        ..init(encrypt, AEADParameters(KeyParameter(key), 128, nonce, bound));
}
