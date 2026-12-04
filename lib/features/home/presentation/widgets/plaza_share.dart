import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/observability/log.dart';
import '../../../../core/theme/tokens.dart';
import '../../../collection/domain/mofi_models.dart';
import 'plaza_layout.dart';

/// 広場のシェア画像の種類（オーナー要望 2026-12-04「どちらか選べるように」）。
enum PlazaShareMode {
  /// 広場ぜんたい。スクロール位置に関係なく全員が入る。縦長 4:5（1080×1350）。
  whole,

  /// いま画面に見えている範囲。構図を自分で選べる。縦長 9:16（1080×1920）。
  visible,
}

/// シェア文面（純粋関数）。SNS の利用時間など個人の数字は入れない。
String buildPlazaShareText(int mofiCount) =>
    'わたしの広場に Mofi が$mofiCount匹 集まりました\n'
    '削ったスマホ時間でかわいいMofiが育つ #Moffy';

/// 広場のシェア画像（PNG）を作る。失敗したら null（呼び出し側は文面だけで共有する）。
///
/// 画面のキャプチャではなく、背景とキャラを同じ配置計算（[PlazaLayout]）で描き直す。
/// こうすると「広場ぜんたい」も作れ、画面上のボタンや札が画像に写り込まない。
///
/// [window] は「いま見えている範囲」を絵の座標（高さ=1）で表したもの。null なら全体。
/// 見えている範囲は切り取らずにそのまま写す（画像の縦の長さを範囲の縦横比に合わせる）。
/// 以前は 9:16 に合わせて上を削っており、画面で見た景色と違っていた（Codex レビュー 2026-12-04）。
Future<Uint8List?> renderPlazaShareImage({
  required List<MofiDexEntry> residents,
  required int stage2Count,
  required int mofiCount,
  Rect? window,
}) async {
  // デコードした画像はネイティブ/GPU のメモリを持つので、終わったら必ず解放する
  // （繰り返しシェアしても溜まらないように / Codex レビュー 2026-12-04）。
  final decoded = <ui.Image>[];
  try {
    const world = 1000.0; // 描画用の絵の高さ（任意の基準値）
    final placed = PlazaLayout.place(
      residents,
      imageHeight: world,
      stage2Count: stage2Count,
    );
    final background = await _loadImage(PlazaLayout.backgroundAsset);
    decoded.add(background);
    final sprites = <String, ui.Image>{};
    for (final p in placed) {
      if (sprites.containsKey(p.spriteKey)) continue;
      final img = await _loadSprite(p);
      decoded.add(img);
      sprites[p.spriteKey] = img;
    }

    const width = 1080.0;
    const header = 150.0;
    const footer = 120.0;
    // 全体は絵の縦横比（正方形）でちょうど 1080×1350（4:5）。見えている範囲は、
    // その縦横比のまま縦の長さを決める（ふつうのスマホでほぼ 9:19 前後）。
    final target = window ??
        const Rect.fromLTWH(0, 0, PlazaLayout.backgroundAspect, 1);
    final areaHeight = (width * target.height / target.width)
        .clamp(width * 0.5, width * 2.4)
        .roundToDouble();
    final height = header + areaHeight + footer;
    final area = Rect.fromLTWH(0, header, width, areaHeight);
    // 上の clamp に掛かる極端な縦横比のときだけ切り取りが起きる。
    final source = PlazaLayout.coverCrop(target, area.width / area.height);

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawRect(
      Rect.fromLTWH(0, 0, width, height),
      Paint()..color = AppColors.bg,
    );

    // 広場（絵の座標 → 画像の座標）。
    canvas.save();
    canvas.clipRect(area);
    final scale = area.width / (source.width * world);
    canvas.translate(
      area.left - source.left * world * scale,
      area.top - source.top * world * scale,
    );
    canvas.scale(scale);
    canvas.drawImageRect(
      background,
      Rect.fromLTWH(
        0,
        0,
        background.width.toDouble(),
        background.height.toDouble(),
      ),
      const Rect.fromLTWH(0, 0, world * PlazaLayout.backgroundAspect, world),
      Paint()..filterQuality = FilterQuality.high,
    );
    for (final p in placed) {
      // 足元の影: 円のぼかしを縦につぶして楕円にする（画面の広場と同じ見た目）。
      final s = p.shadowSize;
      canvas.save();
      canvas.translate(p.feet.dx, p.feet.dy);
      canvas.scale(1, s.height / s.width);
      canvas.drawCircle(
        Offset.zero,
        s.width / 2,
        Paint()
          ..shader = ui.Gradient.radial(
            Offset.zero,
            s.width / 2,
            const [Color(0x8C1C3E12), Color(0x401C3E12), Color(0x001C3E12)],
            const [0, 0.5, 1],
          ),
      );
      canvas.restore();
      final img = sprites[p.spriteKey]!;
      canvas.drawImageRect(
        img,
        Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
        p.frame,
        Paint()..filterQuality = FilterQuality.high,
      );
    }
    canvas.restore();

    // 広場の下端を地色へ溶かす（画面の広場と同じ処理）。
    final fade = Rect.fromLTWH(0, area.bottom - 90, width, 90);
    canvas.drawRect(
      fade,
      Paint()
        ..shader = ui.Gradient.linear(
          fade.topCenter,
          fade.bottomCenter,
          [AppColors.bg.withValues(alpha: 0), AppColors.bg],
        ),
    );

    _paintText(
      canvas,
      'Moffy',
      AppType.display.copyWith(fontSize: 68, color: AppColors.textPrimary),
      const Offset(56, header / 2),
      align: _Align.left,
    );
    _paintText(
      canvas,
      'わたしの広場',
      AppType.title.copyWith(fontSize: 36, color: AppColors.textSecondary),
      const Offset(width - 56, header / 2),
      align: _Align.right,
    );
    _paintText(
      canvas,
      'Mofi $mofiCount匹 ・ SNSを減らすと、卵が育つ',
      AppType.title.copyWith(fontSize: 38, color: AppColors.textPrimary),
      Offset(width / 2, height - footer / 2 - 6),
      align: _Align.center,
    );

    final picture = recorder.endRecording();
    final image = await picture.toImage(width.round(), height.round());
    picture.dispose();
    decoded.add(image);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data?.buffer.asUint8List();
  } catch (e, st) {
    Log.e('renderPlazaShareImage failed', error: e, stack: st);
    return null;
  } finally {
    for (final img in decoded) {
      img.dispose();
    }
  }
}

enum _Align { left, center, right }

void _paintText(
  Canvas canvas,
  String text,
  TextStyle style,
  Offset anchor, {
  required _Align align,
}) {
  final tp = TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: TextDirection.ltr,
  )..layout();
  final dx = switch (align) {
    _Align.left => anchor.dx,
    _Align.center => anchor.dx - tp.width / 2,
    _Align.right => anchor.dx - tp.width,
  };
  tp.paint(canvas, Offset(dx, anchor.dy - tp.height / 2));
}

Future<ui.Image> _loadImage(String asset) async {
  final data = await rootBundle.load(asset);
  final codec = await ui.instantiateImageCodec(data.buffer.asUint8List());
  try {
    return (await codec.getNextFrame()).image;
  } finally {
    codec.dispose();
  }
}

/// 色違いの絵が無いときは通常の絵で描く（画面の広場と同じ扱い）。
Future<ui.Image> _loadSprite(PlacedMofi p) async {
  try {
    return await _loadImage(PlazaLayout.spriteAsset(p.spriteKey));
  } catch (_) {
    final normal = p.spriteKey.replaceAll('_shiny', '');
    return _loadImage(PlazaLayout.spriteAsset(normal));
  }
}
