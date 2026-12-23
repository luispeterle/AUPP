// Makes a user for logging in: prints the two entries, one for the AUPP
// API's `usuarios.json` (the Argon2id hash of the password, LoginKeys.servidor)
// and one for the Worker's `USERS` (the SHA-256 of what the app derives,
// LoginKeys.auth), never the password, with the spaces it may open.
//
//   dart run tool/web_user.dart <user> <space>... < password
//
// The password comes on standard input, never on the command line.
import 'dart:convert';
import 'dart:io';

import 'package:aupp/api/login-crypto.dart';
import 'package:crypto/crypto.dart' show sha256;

void main(List<String> args) {
  if (args.isEmpty) {
    stderr.writeln('uso: web_user.dart <usuário> <espaço>... < senha');
    exit(64);
  }
  final user = args.first.trim().toLowerCase();
  // The password as typed: only the line's end goes, never its spaces (the
  // app does not trim it either).
  final password = stdin.readLineSync() ?? '';
  if (password.length < 12) {
    stderr.writeln('Senha curta demais (mínimo 12)');
    exit(65);
  }
  final scopes = args.skip(1).toList();
  stdout.writeln('usuarios.json (AUPP API):');
  stdout.writeln(
    jsonEncode({
      user: {'auth': LoginKeys.servidor(password), 'scopes': scopes},
    }),
  );
  stdout.writeln('USERS (Worker):');
  stdout.writeln(
    jsonEncode({
      user: {
        'auth': sha256
            .convert(utf8.encode(LoginKeys.auth(user, password)))
            .toString(),
        'scopes': scopes,
      },
    }),
  );
}
