import 'dart:convert';
import 'dart:typed_data';

import 'package:aupp/api/pbkdf2.dart';
import 'package:pointycastle/export.dart';

/// What a person's password becomes ([auth]): one slow derivation
/// (PBKDF2-SHA256, [iterations], salt from the user name) gives a master
/// key, and an HMAC of it the login key. The servers keep only its SHA-256;
/// the home server derives it from the password itself (`auth_da_senha`).
/// Pure Dart: the tool that makes the users uses it too.
class LoginKeys {
  LoginKeys._();

  static const iterations = 600000;

  static String auth(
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
    final mac = HMac(SHA256Digest(), 64)..init(KeyParameter(master));
    return base64Url.encode(
      mac.process(Uint8List.fromList(utf8.encode('auth'))),
    );
  }
}
