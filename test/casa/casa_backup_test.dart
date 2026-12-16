// The home server's daily backup opens with the app's own code, like a
// backup the app made: same seal, same key from the space's key, same pack.
import 'dart:io';

import 'package:aupp/hybrid_sync/hybrid-sync-core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'casa_server.dart';

void main() {
  test('backup_abre_com_o_codigo_do_app', () async {
    final dir = await Directory.systemTemp.createTemp('casa-backup');
    addTearDown(() => dir.delete(recursive: true));
    await Directory('${dir.path}/bancos').create();
    await Directory('${dir.path}/segredos/chaves').create(recursive: true);
    await createAppDatabase('${dir.path}/bancos/eu.db');
    final db = await databaseFactory.openDatabase('${dir.path}/bancos/eu.db');
    await db.insert('space_prefs', {'key': 'marca', 'value': 'do servidor'});
    await db.close();
    const spaceKey = 'CHAVEINVENTADADOESPACO234567';
    await File('${dir.path}/segredos/chaves/eu.txt').writeAsString(spaceKey);

    final build = await Process.run('cargo', [
      'build',
      '--manifest-path',
      'server/casa/Cargo.toml',
    ]);
    expect(build.exitCode, 0, reason: '${build.stderr}');
    final sealedPath = '${dir.path}/aupp_backup_2026-12-16_casa.enc';
    final run = await Process.run(
      'server/casa/target/debug/aupp-casa',
      ['selar', 'eu', sealedPath],
      environment: {
        'AUPP_DADOS': dir.path,
        'AUPP_SEGREDOS': '${dir.path}/segredos',
      },
    );
    expect(run.exitCode, 0, reason: '${run.stderr}');

    final sealed = SealedSnapshot.parse(await File(sealedPath).readAsString());
    expect(sealed.header.device, 'casa');
    expect(sealed.header.payload, payloadDatabase);
    expect(
      DailyBackup.parse('aupp_backup_2026-12-16_casa.enc')?.device,
      'casa',
    );
    final key = deriveKeyIterated((
      password: spaceKey,
      salt: sealed.salt,
      iterations: sealed.iterations,
    ));
    final unpacked = unpackDatabase(openSnapshot(sealed.openWith(key)));
    expect(unpacked.preferences, '{}');
    final restored = File('${dir.path}/restaurado.db');
    await restored.writeAsBytes(unpacked.database);
    final opened = await databaseFactory.openDatabase(restored.path);
    expect(await opened.query('space_prefs', where: "key = 'marca'"), [
      {'key': 'marca', 'value': 'do servidor'},
    ]);
    await opened.close();
  });
}
