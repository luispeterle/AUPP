// Makes a user for logging in on the sync server, as the Worker's USERS
// expects it: the SHA-256 of what the password derives (never the password)
// and each space's key wrapped by the password.
//
//   dart run tool/web_user.dart <user> <space>=<key file>... [+<scope>...] < password
//
// The password comes on standard input, the keys from files: neither is
// ever on the command line. Prints the user's JSON entry.
import 'dart:convert';
import 'dart:io';

import 'package:aupp/hybrid_sync/login-crypto.dart';
import 'package:crypto/crypto.dart' show sha256;

void main(List<String> args) {
  if (args.isEmpty) {
    stderr.writeln('uso: web_user.dart <usuário> <espaço>=<arquivo>... [+escopo] < senha');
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
  final derived = LoginKeys.derive(user, password);
  final keys = <String, String>{};
  final scopes = <String>[];
  for (final arg in args.skip(1)) {
    if (arg.startsWith('+')) {
      scopes.add(arg.substring(1));
      continue;
    }
    final at = arg.indexOf('=');
    final space = arg.substring(0, at);
    final key = File(arg.substring(at + 1)).readAsStringSync().trim();
    keys[space] = LoginKeys.wrapSpaceKey(derived.wrap, key, user: user, space: space);
    scopes.insert(keys.length - 1, space);
  }
  stdout.writeln(jsonEncode({
    user: {
      'auth': sha256.convert(utf8.encode(derived.auth)).toString(),
      'scopes': scopes,
      'keys': keys,
    },
  }));
}
