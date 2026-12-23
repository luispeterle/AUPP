// What a password becomes: the Worker's key and the server's hash (made-up).
import 'package:aupp/api/login-crypto.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the Worker key: the same for any case of the user', () {
    final a = LoginKeys.auth('Ana', 'senha boa de teste');
    expect(a, LoginKeys.auth('ana', 'senha boa de teste'));
    // Argon2id, 19 MiB, 2 passes: the server's tests check the same bytes.
    expect(a, 'KGntS-It5rztex7r6VD-T2hj8eDW3WnZIiGLT4dpmfI=');
    expect(LoginKeys.auth('ana', 'outra senha'), isNot(a));
    expect(LoginKeys.auth('bia', 'senha boa de teste'), isNot(a));
  });

  test('the server hash: Argon2id in PHC, its own salt each time', () {
    final a = LoginKeys.servidor('senha boa de teste');
    final b = LoginKeys.servidor('senha boa de teste');
    expect(
      a,
      matches(
        RegExp(
          r'^\$argon2id\$v=19\$m=65536,t=3,p=4\$[A-Za-z0-9+/]{22}\$[A-Za-z0-9+/]{43}$',
        ),
      ),
    );
    expect(a, isNot(b));
    expect(a, isNot(contains('senha')));
  });
}
