import 'dart:math' as math;
import 'dart:ui';

import '../../../../core/art/mofi_sprite_bounds.dart';
import '../../../collection/domain/mofi_models.dart';

/// ホームの「広場」の配置計算（画面描画とシェア画像の両方で使う・純粋関数）。
///
/// 座標の考え方: 背景の絵（正方形）の高さを 1 とした「絵の座標」で立ち位置を決め、
/// 実際の表示では絵の表示高さを掛けて使う。これで画面の高さが違う端末でも、
/// シェア画像でも、キャラは背景の同じ場所・同じ比率の大きさで立つ。
abstract final class PlazaLayout {
  /// 広場の背景（手前に広い草原、奥に山・川・城・滝）。
  static const backgroundAsset = 'assets/images/bg/home_stage.jpg';

  /// 背景の縦横比（幅 / 高さ）。絵を差し替えたらここも合わせる。
  static const backgroundAspect = 1.0;

  /// 開いたときに見せる位置（絵の幅に対する左端の割合）。城が見える右寄り。
  /// 左へスワイプすると滝のほうが見える（オーナー承認 2026-12-04）。
  static const initialViewLeft = 0.38;

  /// 一度に立たせる最大数。これより多いときは最近仲間になった子を優先し、
  /// 全員は図鑑で見る（右上の「Mofi ◯匹」から）。
  static int get maxResidents => spots.length;

  /// 立ち位置（優先順）。値は 700×700 の見本で決めた位置を絵の座標へ直したもの。
  ///   * 1〜6 は開いたときに見える範囲（城の側）。数が少なくても画面に出るように先に埋める。
  ///   * 7〜12 は左へスワイプした先（滝の側）と、地平線近くの奥。
  /// 奥（足元が上）ほど小さくして遠近感を出す。足元はすべて草原の上（地平線≈0.56 より下）。
  static final List<PlazaSpot> spots = [
    _s(460, 648, 128),
    _s(362, 574, 108),
    _s(568, 580, 110),
    _s(425, 470, 76),
    _s(612, 448, 62),
    _s(515, 432, 54),
    _s(150, 604, 112),
    _s(245, 662, 118),
    _s(62, 480, 78),
    _s(262, 450, 62),
    _s(335, 422, 50),
    _s(140, 440, 58),
  ];

  // 見本は絵を 700px で表示し、上端を 4px はみ出させていた（y に +4 して絵の座標へ）。
  static PlazaSpot _s(double x, double y, double size) =>
      PlazaSpot(x / 700, (y + 4) / 700, size / 700);

  /// 広場に立たせる子を選ぶ。発見済みだけを、最近仲間になった順に [maxResidents] まで。
  static List<MofiDexEntry> pickResidents(List<MofiDexEntry> entries) {
    final found = entries.where((e) => e.discovered).toList();
    // 発見日時の新しい順。日時が無い・同じなら図鑑の並び順（安定させて毎回同じ配置に）。
    found.sort((a, b) {
      final at = a.discoveredAt, bt = b.discoveredAt;
      if (at != null && bt != null && at != bt) return bt.compareTo(at);
      if (at == null && bt != null) return 1;
      if (at != null && bt == null) return -1;
      final bySpecies = a.species.sortOrder.compareTo(b.species.sortOrder);
      if (bySpecies != 0) return bySpecies;
      return (a.isShiny ? 1 : 0).compareTo(b.isShiny ? 1 : 0);
    });
    return found.take(maxResidents).toList();
  }

  /// 種族ごとの大きさ（オーナー要望 2026-12-04「ドラゴンなどは大きく、スライムなどは小さく」）。
  /// 同じ立ち位置でも、ドラゴン＞獣＞小動物＞スライムの順に大きく立つ。
  /// 「もっと差をつけて」（同日）で、ドラゴンはスライムの約2.3倍の背丈に広げた。
  static double familyScale(MofiFamily family) => switch (family) {
        MofiFamily.slime => 0.62,
        MofiFamily.critter => 0.85,
        MofiFamily.beast => 1.15,
        MofiFamily.dragon => 1.45,
      };

  /// 大人（進化後）はベビーよりこれだけ大きい。
  static const adultScale = 1.2;

  /// 画像のファイル名キー（例: 'slime_01_1', 'dragon_03_2_shiny'）。
  static String spriteKey(MofiDexEntry e, int stage) =>
      '${e.species.id}_$stage${e.isShiny ? '_shiny' : ''}';

  static String spriteAsset(String key) => 'assets/images/mofi/mofi_$key.png';

  /// 表に無い画像（新しく追加して表を作り直していない等）の控えめな既定値。
  static const _fallbackBounds = MofiSpriteBounds(512, 512, 40, 40, 472, 472);

  /// [residents] を立ち位置に割り当て、奥から手前の順（描く順）に並べて返す。
  /// [imageHeight] は背景の絵の表示高さ。返す座標は絵の左上が原点。
  static List<PlacedMofi> place(
    List<MofiDexEntry> residents, {
    required double imageHeight,
    required int stage2Count,
  }) {
    final imageWidth = imageHeight * backgroundAspect;
    final placed = <PlacedMofi>[];
    for (var i = 0; i < residents.length && i < spots.length; i++) {
      final e = residents[i];
      final spot = spots[i];
      final stage = e.evolutionStage(stage2Count);
      final key = spriteKey(e, stage);
      final b = kMofiSpriteBounds[key] ??
          kMofiSpriteBounds[spriteKey(e, 1)] ??
          _fallbackBounds;
      placed.add(
        PlacedMofi(
          entry: e,
          stage: stage,
          spriteKey: key,
          frame: spriteFrame(
            bounds: b,
            centerX: spot.x * imageWidth,
            feetY: spot.feetY * imageHeight,
            size: spot.size * imageHeight,
            scale: familyScale(e.species.family) * (stage == 2 ? adultScale : 1),
          ),
          bounds: b,
        ),
      );
    }
    placed.sort((a, b) => a.feet.dy.compareTo(b.feet.dy));
    return placed;
  }

  /// 画像1枚の表示枠。絵の部分（不透明部分）の高さを [size] の8割×[scale] にそろえ、
  /// 横に広い絵（翼を広げたドラゴン等）は幅が高さの1.35倍を超えないよう縮める。
  /// 絵の部分の下端が [feetY]、左右の中心が [centerX] に来る。
  /// [scale] は種族と進化段階による大きさの差（[familyScale]・[adultScale]）。
  static Rect spriteFrame({
    required MofiSpriteBounds bounds,
    required double centerX,
    required double feetY,
    required double size,
    double scale = 1.0,
  }) {
    final target = size * 0.80 * scale;
    final cw = (bounds.right - bounds.left).toDouble();
    final ch = (bounds.bottom - bounds.top).toDouble();
    var s = target / ch;
    if (cw * s > target * 1.35) s = target * 1.35 / cw;
    return Rect.fromLTWH(
      centerX - (bounds.left + bounds.right) / 2 * s,
      feetY - bounds.bottom * s,
      bounds.width * s,
      bounds.height * s,
    );
  }

  /// [source]（絵の座標の矩形）を、縦横比 [aspect]（幅/高さ）の枠いっぱいに
  /// 映すための切り取り範囲。横に余れば左右を均等に、縦に余れば上（空）を削る
  /// （キャラが立つ草原を残すため）。
  static Rect coverCrop(Rect source, double aspect) {
    final current = source.width / source.height;
    if (current > aspect) {
      final w = source.height * aspect;
      return Rect.fromLTWH(source.center.dx - w / 2, source.top, w, source.height);
    }
    final h = source.width / aspect;
    return Rect.fromLTWH(source.left, source.bottom - h, source.width, h);
  }
}

/// 立ち位置（絵の座標。x=足元の左右中心、feetY=足元の高さ、size=手前ほど大きい基準の大きさ）。
class PlazaSpot {
  const PlazaSpot(this.x, this.feetY, this.size);
  final double x;
  final double feetY;
  final double size;
}

/// 立ち位置に割り当てた1匹（座標は絵の左上が原点）。
class PlacedMofi {
  const PlacedMofi({
    required this.entry,
    required this.stage,
    required this.spriteKey,
    required this.frame,
    required this.bounds,
  });

  final MofiDexEntry entry;
  final int stage;
  final String spriteKey;

  /// 画像全体（透明な余白を含む）の表示枠。
  final Rect frame;
  final MofiSpriteBounds bounds;

  double get _scale => frame.width / bounds.width;

  /// 絵の部分（不透明部分）だけの枠。タップの当たり判定と影の幅に使う。
  Rect get content => Rect.fromLTRB(
        frame.left + bounds.left * _scale,
        frame.top + bounds.top * _scale,
        frame.left + bounds.right * _scale,
        frame.top + bounds.bottom * _scale,
      );

  /// 足元（絵の部分の下端の中央）。
  Offset get feet => Offset(content.center.dx, content.bottom);

  /// 足元の影の大きさ。
  Size get shadowSize {
    final w = content.width * 0.76;
    return Size(w, math.max(8, content.width * 0.18));
  }
}
