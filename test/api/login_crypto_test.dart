// What a password becomes: a login key for the server and, apart, the key
// that opens each space's key; the server never gets the second (made-up).
import 'package:aupp/api/login-crypto.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const spaceKey = 'CHAVEDOESPACOCOMMAISDEVINTECARACTERESAQUI';

  test('the same password gives the same keys; login and opening differ', () {
    final a = LoginKeys.derive('Ana', 'senha boa de teste', iterations: 1000);
    final b = LoginKeys.derive('ana', 'senha boa de teste', iterations: 1000);
    expect(a.auth, b.auth);
    expect(a.wrap, b.wrap);
    expect(a.auth, isNot(contains(String.fromCharCodes(a.wrap))));
    expect(a.auth.length, greaterThan(40));
  });

  test('another password or user gives other keys', () {
    final a = LoginKeys.derive('ana', 'senha boa de teste', iterations: 1000);
    expect(
      LoginKeys.derive('ana', 'outra senha', iterations: 1000).auth,
      isNot(a.auth),
    );
    expect(
      LoginKeys.derive('bia', 'senha boa de teste', iterations: 1000).auth,
      isNot(a.auth),
    );
  });

  test('a wrapped space key opens only with the same password', () {
    final keys = LoginKeys.derive(
      'ana',
      'senha boa de teste',
      iterations: 1000,
    );
    final wrapped = LoginKeys.wrapSpaceKey(
      keys.wrap,
      spaceKey,
      user: 'ana',
      space: 'p-1',
    );
    expect(wrapped, isNot(contains(spaceKey)));
    expect(
      LoginKeys.unwrapSpaceKey(keys.wrap, wrapped, user: 'ana', space: 'p-1'),
      spaceKey,
    );
    final other = LoginKeys.derive('ana', 'outra senha', iterations: 1000);
    expect(
      () => LoginKeys.unwrapSpaceKey(
        other.wrap,
        wrapped,
        user: 'ana',
        space: 'p-1',
      ),
      throwsA(anything),
    );
    // Sealed for one space, it does not open as another's.
    expect(
      () => LoginKeys.unwrapSpaceKey(
        keys.wrap,
        wrapped,
        user: 'ana',
        space: 'eu',
      ),
      throwsA(anything),
    );
  });

  test('the login uses 600 thousand rounds', () {
    expect(LoginKeys.iterations, 600000);
  });
}
