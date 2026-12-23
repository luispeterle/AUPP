import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

/// What a person's password becomes. Pure Dart: the tool that makes the
/// users uses it too.
///
/// - [servidor]: the AUPP API's `usuarios.json` keeps an Argon2id hash
///   (PHC, its own random salt, 64 MiB, 3 passes, 4 lanes: RFC 9106); the
///   app sends the password and the server checks it (`acesso.rs`).
/// - [auth]: the Worker never sees the password: the app derives this one
///   (Argon2id, 19 MiB, 2 passes, the user's salt) and the Worker keeps its
///   SHA-256.
class LoginKeys {
  LoginKeys._();

  static String auth(String user, String password) => base64Url.encode(
    _argon2id(
      utf8.encode(password),
      utf8.encode('aupp-login:${user.trim().toLowerCase()}'),
      memoria: 19456,
      passadas: 2,
      faixas: 1,
    ),
  );

  /// `$argon2id$v=19$m=65536,t=3,p=4$<salt>$<hash>`, as the server's
  /// `hash_da_senha` makes it.
  static String servidor(String password) {
    final random = Random.secure();
    final sal = Uint8List.fromList([
      for (var i = 0; i < 16; i++) random.nextInt(256),
    ]);
    final hash = _argon2id(
      utf8.encode(password),
      sal,
      memoria: 65536,
      passadas: 3,
      faixas: 4,
    );
    return '\$argon2id\$v=19\$m=65536,t=3,p=4\$${_b64(sal)}\$${_b64(hash)}';
  }

  /// PHC's base64: standard alphabet, no padding.
  static String _b64(List<int> bytes) =>
      base64.encode(bytes).replaceAll('=', '');

  static Uint8List _argon2id(
    List<int> senha,
    List<int> sal, {
    required int memoria,
    required int passadas,
    required int faixas,
  }) {
    final g = Argon2BytesGenerator()
      ..init(
        Argon2Parameters(
          Argon2Parameters.ARGON2_id,
          Uint8List.fromList(sal),
          desiredKeyLength: 32,
          iterations: passadas,
          memory: memoria,
          lanes: faixas,
          version: Argon2Parameters.ARGON2_VERSION_13,
        ),
      );
    return g.process(Uint8List.fromList(senha));
  }
}
