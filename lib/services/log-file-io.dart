import 'dart:io';

import 'package:aupp/services/logger.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:talker_flutter/talker_flutter.dart';

/// On the computer, everything the app logs (but debug) also goes to
/// `aupp.log` in the app's folder (~/.local/share/app.aupp on Linux), to
/// read what happened after the fact. Over 5 MB at start, the file moves to
/// `aupp.log.1` (the one before goes).
Future<void> startLogFile() async {
  if (!(Platform.isLinux || Platform.isWindows || Platform.isMacOS)) return;
  try {
    final dir = await getApplicationSupportDirectory();
    final file = File(p.join(dir.path, 'aupp.log'));
    if (await file.exists() && await file.length() > 5 * 1024 * 1024) {
      await file.rename('${file.path}.1');
    }
    final sink = file.openWrite(mode: FileMode.append);
    sink.writeln('--- ${DateTime.now().toIso8601String()} app aberto');
    globalTalker.stream.listen((data) {
      if (data.logLevel == LogLevel.debug || data.logLevel == LogLevel.verbose) {
        return;
      }
      final time = data.time.toIso8601String().substring(0, 23);
      final level = data.logLevel?.name ?? data.title ?? '';
      final error = data.exception ?? data.error;
      sink.writeln(
        '$time $level ${data.message ?? ''}'
        '${error == null ? '' : ' | $error'}'
        '${data.stackTrace == null || error == null ? '' : '\n${data.stackTrace}'}',
      );
    });
  } catch (_) {
    // No log file: the app goes on without it.
  }
}
