// What a password becomes: the login key the servers check (made-up).
import 'package:aupp/api/login-crypto.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'the same password gives the same key, whatever the case of the user',
    () {
      final a = LoginKeys.auth('Ana', 'senha boa de teste', iterations: 1000);
      expect(a, LoginKeys.auth('ana', 'senha boa de teste', iterations: 1000));
      expect(a, isNot(contains('senha')));
      expect(a.length, greaterThan(40));
    },
  );

  test('another password or user gives other keys', () {
    final a = LoginKeys.auth('ana', 'senha boa de teste', iterations: 1000);
    expect(LoginKeys.auth('ana', 'outra senha', iterations: 1000), isNot(a));
    expect(
      LoginKeys.auth('bia', 'senha boa de teste', iterations: 1000),
      isNot(a),
    );
  });

  test('the login uses 600 thousand rounds', () {
    expect(LoginKeys.iterations, 600000);
  });
}
