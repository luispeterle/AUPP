import 'dart:typed_data';

/// PBKDF2-HMAC-SHA256 (RFC 8018), the same bytes as any other, done fast:
/// the HMAC's inner and outer pads are hashed once, so each round is two
/// SHA-256 blocks over fixed buffers, with no allocation. The library one
/// took about 10 s for 600 thousand rounds on a computer.
Uint8List pbkdf2Sha256(
  Uint8List password,
  Uint8List salt,
  int iterations,
  int length,
) {
  // A key longer than the block is hashed first (HMAC).
  final key = password.length > 64 ? _Sha256.hash(password) : password;
  final ipad = Uint8List(64)..fillRange(0, 64, 0x36);
  final opad = Uint8List(64)..fillRange(0, 64, 0x5c);
  for (var i = 0; i < key.length; i++) {
    ipad[i] ^= key[i];
    opad[i] ^= key[i];
  }
  final inner = _Sha256.state()..compress(ipad, 0);
  final outer = _Sha256.state()..compress(opad, 0);

  final out = Uint8List(length);
  final blocks = (length + 31) ~/ 32;
  final u = Uint32List(8);
  final acc = Uint32List(8);
  // One message block holding a 32-byte digest, padded for 64 + 32 bytes.
  final block = Uint8List(64);
  block[32] = 0x80;
  block[62] = 0x03; // (64 + 32) * 8 = 768 bits
  final work = _Sha256.state();

  for (var b = 1; b <= blocks; b++) {
    // U1 = HMAC(P, S || INT(b)).
    final first = Uint8List(salt.length + 4)
      ..setRange(0, salt.length, salt)
      ..[salt.length] = b >> 24
      ..[salt.length + 1] = b >> 16
      ..[salt.length + 2] = b >> 8
      ..[salt.length + 3] = b;
    final innerDigest = inner.copy().finish(first, 64);
    final outerDigest = outer.copy().finish(innerDigest, 64);
    _toWords(outerDigest, u);
    acc.setAll(0, u);
    for (var i = 1; i < iterations; i++) {
      // Inner: H(ipad || U), then outer: H(opad || inner).
      _fromWords(u, block);
      work.setFrom(inner);
      work.compress(block, 0);
      work.writeWords(u);
      _fromWords(u, block);
      work.setFrom(outer);
      work.compress(block, 0);
      work.writeWords(u);
      for (var j = 0; j < 8; j++) {
        acc[j] ^= u[j];
      }
    }
    final bytes = Uint8List(32);
    _fromWords(acc, bytes);
    final start = (b - 1) * 32;
    final end = (start + 32 > length) ? length : start + 32;
    out.setRange(start, end, bytes);
  }
  return out;
}

void _toWords(Uint8List bytes, Uint32List words) {
  for (var i = 0; i < 8; i++) {
    words[i] =
        bytes[i * 4] << 24 |
        bytes[i * 4 + 1] << 16 |
        bytes[i * 4 + 2] << 8 |
        bytes[i * 4 + 3];
  }
}

void _fromWords(Uint32List words, Uint8List bytes) {
  for (var i = 0; i < 8; i++) {
    final w = words[i];
    bytes[i * 4] = w >> 24;
    bytes[i * 4 + 1] = w >> 16;
    bytes[i * 4 + 2] = w >> 8;
    bytes[i * 4 + 3] = w;
  }
}

const _k = <int>[
  0x428a2f98,
  0x71374491,
  0xb5c0fbcf,
  0xe9b5dba5,
  0x3956c25b,
  0x59f111f1,
  0x923f82a4,
  0xab1c5ed5,
  0xd807aa98,
  0x12835b01,
  0x243185be,
  0x550c7dc3,
  0x72be5d74,
  0x80deb1fe,
  0x9bdc06a7,
  0xc19bf174,
  0xe49b69c1,
  0xefbe4786,
  0x0fc19dc6,
  0x240ca1cc,
  0x2de92c6f,
  0x4a7484aa,
  0x5cb0a9dc,
  0x76f988da,
  0x983e5152,
  0xa831c66d,
  0xb00327c8,
  0xbf597fc7,
  0xc6e00bf3,
  0xd5a79147,
  0x06ca6351,
  0x14292967,
  0x27b70a85,
  0x2e1b2138,
  0x4d2c6dfc,
  0x53380d13,
  0x650a7354,
  0x766a0abb,
  0x81c2c92e,
  0x92722c85,
  0xa2bfe8a1,
  0xa81a664b,
  0xc24b8b70,
  0xc76c51a3,
  0xd192e819,
  0xd6990624,
  0xf40e3585,
  0x106aa070,
  0x19a4c116,
  0x1e376c08,
  0x2748774c,
  0x34b0bcb5,
  0x391c0cb3,
  0x4ed8aa4a,
  0x5b9cca4f,
  0x682e6ff3,
  0x748f82ee,
  0x78a5636f,
  0x84c87814,
  0x8cc70208,
  0x90befffa,
  0xa4506ceb,
  0xbef9a3f7,
  0xc67178f2,
];

/// SHA-256 with its state open: compress blocks, copy states, finish.
class _Sha256 {
  _Sha256._(this.h);

  final Uint32List h;
  final Uint32List _w = Uint32List(64);

  static _Sha256 state() => _Sha256._(
    Uint32List.fromList(const [
      0x6a09e667,
      0xbb67ae85,
      0x3c6ef372,
      0xa54ff53a,
      0x510e527f,
      0x9b05688c,
      0x1f83d9ab,
      0x5be0cd19,
    ]),
  );

  static Uint8List hash(Uint8List data) => state().finish(data, 0);

  _Sha256 copy() => _Sha256._(Uint32List.fromList(h));

  void setFrom(_Sha256 other) => h.setAll(0, other.h);

  void writeWords(Uint32List out) => out.setAll(0, h);

  /// Hashes [data] after [done] bytes already compressed; the digest.
  Uint8List finish(Uint8List data, int done) {
    final total = done + data.length;
    final padded = Uint8List(((data.length + 9 + 63) ~/ 64) * 64)
      ..setRange(0, data.length, data)
      ..[data.length] = 0x80;
    final bits = total * 8;
    for (var i = 0; i < 8; i++) {
      padded[padded.length - 1 - i] = (bits >> (8 * i)) & 0xff;
    }
    for (var offset = 0; offset < padded.length; offset += 64) {
      compress(padded, offset);
    }
    final out = Uint8List(32);
    _fromWords(h, out);
    return out;
  }

  void compress(Uint8List block, int offset) {
    final w = _w;
    for (var t = 0; t < 16; t++) {
      final i = offset + t * 4;
      w[t] =
          block[i] << 24 |
          block[i + 1] << 16 |
          block[i + 2] << 8 |
          block[i + 3];
    }
    for (var t = 16; t < 64; t++) {
      final x = w[t - 15], y = w[t - 2];
      final s0 = ((x >> 7) | (x << 25)) ^ ((x >> 18) | (x << 14)) ^ (x >> 3);
      final s1 = ((y >> 17) | (y << 15)) ^ ((y >> 19) | (y << 13)) ^ (y >> 10);
      w[t] = (w[t - 16] + s0 + w[t - 7] + s1) & 0xffffffff;
    }
    var a = h[0], b = h[1], c = h[2], d = h[3];
    var e = h[4], f = h[5], g = h[6], hh = h[7];
    for (var t = 0; t < 64; t++) {
      final s1 =
          (((e >> 6) | (e << 26)) ^
              ((e >> 11) | (e << 21)) ^
              ((e >> 25) | (e << 7))) &
          0xffffffff;
      final ch = (e & f) ^ (~e & 0xffffffff & g);
      final t1 = (hh + s1 + ch + _k[t] + w[t]) & 0xffffffff;
      final s0 =
          (((a >> 2) | (a << 30)) ^
              ((a >> 13) | (a << 19)) ^
              ((a >> 22) | (a << 10))) &
          0xffffffff;
      final maj = (a & b) ^ (a & c) ^ (b & c);
      final t2 = (s0 + maj) & 0xffffffff;
      hh = g;
      g = f;
      f = e;
      e = (d + t1) & 0xffffffff;
      d = c;
      c = b;
      b = a;
      a = (t1 + t2) & 0xffffffff;
    }
    h[0] = (h[0] + a) & 0xffffffff;
    h[1] = (h[1] + b) & 0xffffffff;
    h[2] = (h[2] + c) & 0xffffffff;
    h[3] = (h[3] + d) & 0xffffffff;
    h[4] = (h[4] + e) & 0xffffffff;
    h[5] = (h[5] + f) & 0xffffffff;
    h[6] = (h[6] + g) & 0xffffffff;
    h[7] = (h[7] + hh) & 0xffffffff;
  }
}
