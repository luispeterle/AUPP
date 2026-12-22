// Makes a user for logging in, as `usuarios.json` (the home server's and the
// Worker's) expects it: the SHA-256 of what the password derives (never the
// password) and the spaces it may open.
//
//   dart run tool/web_user.dart <user> <space>... < password
//
// The password comes on standard input, never on the command line. Prints
// the user's JSON entry.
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
  final auth = LoginKeys.auth(user, password);
  stdout.writeln(
    jsonEncode({
      user: {
        'auth': sha256.convert(utf8.encode(auth)).toString(),
        'scopes': args.skip(1).toList(),
      },
    }),
  );
}
