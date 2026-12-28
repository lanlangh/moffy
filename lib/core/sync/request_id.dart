import 'dart:math';

final Random _random = Random.secure();

/// サーバーへの頼みごと1回ぶんの番号を作る（UUID v4 の形）。
///
/// 返事が届かなかった頼みごとをやり直すとき、同じ番号を送ると、サーバーは「同じ1回」として
/// 扱える（もう一度は引かない）。番号そのものに意味は無い（推測されにくい乱数）。
String newRequestId() {
  final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40; // 版（4）
  bytes[8] = (bytes[8] & 0x3f) | 0x80; // 種類
  String hex(int start, int end) => bytes
      .sublist(start, end)
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join();
  return '${hex(0, 4)}-${hex(4, 6)}-${hex(6, 8)}-${hex(8, 10)}-${hex(10, 16)}';
}
