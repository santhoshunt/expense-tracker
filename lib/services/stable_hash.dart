import 'dart:convert';

const int _fnvOffset = 0xcbf29ce484222325;
const int _fnvPrime = 0x100000001b3;

/// FNV-1a 64-bit hash of [text]'s UTF-8 bytes, as 16 hex characters. The
/// same on every run and every device, unlike [String.hashCode], so it can
/// be stored and compared after a restore. Not a security hash: it keeps
/// text out of storage, it does not hide guessable text.
String stableHash(String text) {
  final h = stableHashStart(text);
  // Two unsigned halves: the 64-bit value is often negative in Dart.
  return (h >>> 32).toRadixString(16).padLeft(8, '0') +
      (h & 0xFFFFFFFF).toRadixString(16).padLeft(8, '0');
}

/// The value [stableHash] writes in hex, for text that starts with [text]:
/// [stableHashMore] carries it on over the bytes that follow. Hashing many
/// texts that share a start costs the shared part once.
int stableHashStart(String text) =>
    stableHashMore(_fnvOffset, utf8.encode(text));

/// [h] carried on over [bytes], UTF-8 bytes of the text that follows.
int stableHashMore(int h, List<int> bytes) {
  for (final b in bytes) {
    h ^= b;
    h *= _fnvPrime;
  }
  return h;
}

/// The value [hex], as [stableHash] wrote it, stands for; null for text it
/// did not write.
int? stableHashValue(String hex) {
  if (hex.length != 16) return null;
  final high = int.tryParse(hex.substring(0, 8), radix: 16);
  final low = int.tryParse(hex.substring(8), radix: 16);
  if (high == null || low == null) return null;
  return (high << 32) | low;
}
