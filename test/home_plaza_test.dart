import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moffy/core/art/mofi_sprite_bounds.dart';
import 'package:moffy/features/collection/data/collection_repository.dart';
import 'package:moffy/features/collection/domain/mofi_models.dart';
import 'package:moffy/features/collection/presentation/widgets/mofi_detail_sheet.dart';
import 'package:moffy/features/home/presentation/widgets/home_plaza.dart';
import 'package:moffy/features/home/presentation/widgets/plaza_layout.dart';
import 'package:moffy/features/home/presentation/widgets/plaza_share.dart';

/// ホームの「広場」（オーナー承認 2026-12-04）の回帰テスト。
///
/// 固定したいこと:
///   * キャラは草原の上に立ち、見た目の大きさと足元がそろう（画像ごとの余白の差に負けない）。
///   * 0匹・少数・多数で出し分ける（0匹は説明、多いときは最近の子を優先して12匹まで）。
///   * キャラをタップすると図鑑の詳細が開く。
///   * 孵化できる卵があると「孵化できます」の札が出る（放置を防ぐ）。
///   * シェアの文面に個人の数字（SNSの利用時間など）が入らない。
void main() {
  group('配置の計算', () {
    test('すべての Mofi 画像に実寸の表がある（画像を足したら tools/art/mofi_bounds.mjs を再実行）', () {
      final files = Directory('assets/images/mofi')
          .listSync()
          .whereType<File>()
          .map((f) => f.uri.pathSegments.last)
          .where((n) => n.endsWith('.png'))
          .map((n) => n.replaceFirst('mofi_', '').replaceFirst('.png', ''))
          .toList();
      expect(files, isNotEmpty);
      final missing = files.where((k) => !kMofiSpriteBounds.containsKey(k));
      expect(missing, isEmpty);
    });

    test('立ち位置はすべて草原の上（地平線より下・絵の中）', () {
      expect(PlazaLayout.spots, hasLength(12));
      for (final s in PlazaLayout.spots) {
        expect(s.x, inInclusiveRange(0.05, 0.95));
        expect(s.feetY, inInclusiveRange(0.58, 0.97));
      }
    });

    test('奥ほど小さい（足元が上の位置ほど小さくして遠近感を出す）', () {
      final byDepth = [...PlazaLayout.spots]
        ..sort((a, b) => a.feetY.compareTo(b.feetY));
      // いちばん奥とその次は、いちばん手前の半分以下の大きさ。
      expect(byDepth.first.size, lessThan(byDepth.last.size * 0.5));
    });

    test('余白の量が違う画像でも、見た目の高さと足元がそろう', () {
      const tall = MofiSpriteBounds(512, 512, 77, 20, 436, 492);
      const short = MofiSpriteBounds(512, 512, 19, 56, 491, 457);
      for (final b in [tall, short]) {
        final f = PlazaLayout.spriteFrame(
          bounds: b,
          centerX: 300,
          feetY: 600,
          size: 100,
        );
        final s = f.width / b.width;
        final contentBottom = f.top + b.bottom * s;
        final contentCenter = f.left + (b.left + b.right) / 2 * s;
        expect(contentBottom, closeTo(600, 0.001));
        expect(contentCenter, closeTo(300, 0.001));
        // 横に広すぎない絵は、絵の部分の高さが基準の8割。
        final contentWidth = (b.right - b.left) * s;
        if (contentWidth <= 80 * 1.35) {
          expect((b.bottom - b.top) * s, closeTo(80, 0.001));
        }
      }
    });

    test('翼を広げた横長の絵は、幅が高さの1.35倍までに縮む', () {
      const wide = MofiSpriteBounds(512, 512, 19, 90, 492, 423);
      final f = PlazaLayout.spriteFrame(
        bounds: wide,
        centerX: 0,
        feetY: 0,
        size: 100,
      );
      final s = f.width / wide.width;
      expect((wide.right - wide.left) * s, closeTo(80 * 1.35, 0.001));
    });

    test('種族で大きさが違う: ドラゴン＞獣＞小動物＞スライム、大人はベビーより大きい', () {
      double heightOf(MofiFamily family, int stage) {
        final e = MofiDexEntry(
          species: kMofiSpeciesSeed.firstWhere((s) => s.family == family),
          isShiny: false,
          discovered: true,
          discoveredAt: DateTime(2026, 11, 1),
          obtainedCount: stage == 2 ? 3 : 1,
        );
        final p = PlazaLayout.place(
          [e],
          imageHeight: 700,
          stage2Count: 3,
        ).single;
        return p.content.height;
      }

      final dragon = heightOf(MofiFamily.dragon, 1);
      final beast = heightOf(MofiFamily.beast, 1);
      final critter = heightOf(MofiFamily.critter, 1);
      final slime = heightOf(MofiFamily.slime, 1);
      // 横に広い絵は幅で縮むことがあるので、高さではなく倍率の並びで比べる。
      expect(PlazaLayout.familyScale(MofiFamily.dragon),
          greaterThan(PlazaLayout.familyScale(MofiFamily.beast)),);
      expect(PlazaLayout.familyScale(MofiFamily.beast),
          greaterThan(PlazaLayout.familyScale(MofiFamily.critter)),);
      expect(PlazaLayout.familyScale(MofiFamily.critter),
          greaterThan(PlazaLayout.familyScale(MofiFamily.slime)),);
      expect(dragon, greaterThan(slime));
      expect(beast, greaterThan(slime));
      expect(critter, greaterThan(slime));
      expect(heightOf(MofiFamily.slime, 2), greaterThan(slime));
    });

    test('発見済みだけを、新しい順に12匹まで選ぶ', () {
      final entries = _entries(found: 15, undiscovered: 5);
      final picked = PlazaLayout.pickResidents(entries);
      expect(picked, hasLength(12));
      expect(picked.every((e) => e.discovered), isTrue);
      for (var i = 1; i < picked.length; i++) {
        expect(
          picked[i - 1].discoveredAt!.isAfter(picked[i].discoveredAt!),
          isTrue,
        );
      }
    });

    test('シェア用の切り取り: 横に余れば左右を、縦に余れば空（上）を削る', () {
      final wide = PlazaLayout.coverCrop(const Rect.fromLTWH(0, 0, 1, 1), 0.5);
      expect(wide.width, closeTo(0.5, 1e-9));
      expect(wide.center.dx, closeTo(0.5, 1e-9));
      final tall =
          PlazaLayout.coverCrop(const Rect.fromLTWH(0.3, 0, 0.5, 1), 1.0);
      expect(tall.height, closeTo(0.5, 1e-9));
      expect(tall.bottom, closeTo(1, 1e-9)); // 草原（下）は残る
    });

    test('シェアの文面: 匹数とハッシュタグだけで、利用時間などの数字は入れない', () {
      final text = buildPlazaShareText(7);
      expect(text, contains('Mofi が7匹'));
      expect(text, contains('#Moffy'));
      expect(text, isNot(contains('分')));
    });
  });

  group('広場の表示', () {
    Future<void> pumpPlaza(
      WidgetTester tester, {
      required int found,
      bool canHatch = false,
      VoidCallback? onOpenEggs,
      Size screen = const Size(390, 844),
      double height = 700,
      bool fail = false,
    }) async {
      tester.view.physicalSize = screen * 3;
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      final state = CollectionState(
        entries: _entries(found: found, undiscovered: 3),
        totalEntries: 40,
        isOffline: false,
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            collectionStateProvider.overrideWith(
              (ref) async => fail ? throw Exception('offline') : state,
            ),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: HomePlaza(
                  height: height,
                  topBar: const Text('Moffy'),
                  canHatch: canHatch,
                  onOpenEggs: onOpenEggs ?? () {},
                  onOpenCollection: () {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
    }

    Finder sprites() => find.byWidgetPredicate(
          (w) =>
              w.key is ValueKey<String> &&
              (w.key! as ValueKey<String>).value.startsWith('plaza-mofi-'),
        );

    testWidgets('0匹: 説明と「たまごを見る」が出て、匹数とシェアは出ない', (tester) async {
      var opened = 0;
      await pumpPlaza(tester, found: 0, onOpenEggs: () => opened++);
      expect(find.text('ここはMofiたちの広場'), findsOneWidget);
      expect(sprites(), findsNothing);
      expect(find.byKey(const Key('plaza-count-chip')), findsNothing);
      expect(find.byKey(const Key('plaza-share')), findsNothing);
      await tester.tap(find.text('たまごを見る'));
      expect(opened, 1);
    });

    testWidgets('3匹: 3匹が立ち、「Mofi 3匹」とシェアが出る', (tester) async {
      await pumpPlaza(tester, found: 3);
      expect(sprites(), findsNWidgets(3));
      expect(find.text('Mofi 3匹'), findsOneWidget);
      expect(find.byKey(const Key('plaza-share')), findsOneWidget);
      expect(find.text('ここはMofiたちの広場'), findsNothing);
    });

    testWidgets('15匹: 立つのは12匹まで、匹数は全員分', (tester) async {
      await pumpPlaza(tester, found: 15);
      expect(sprites(), findsNWidgets(12));
      expect(find.text('Mofi 15匹'), findsOneWidget);
    });

    testWidgets('キャラをタップすると図鑑の詳細が開く', (tester) async {
      await pumpPlaza(tester, found: 3);
      // 開いたときに見える範囲にいる子（いちばん新しい子＝手前の真ん中）。
      final newest = find.byKey(
        ValueKey('plaza-mofi-${_entries(found: 3, undiscovered: 0).last.dexKey}'),
      );
      expect(newest, findsOneWidget);
      await tester.tap(newest);
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(MofiDetailSheet), findsOneWidget);
    });

    testWidgets('孵化できる卵があると「孵化できます」の札が出て、たまごへ移る', (tester) async {
      var opened = 0;
      await pumpPlaza(tester, found: 3, canHatch: true, onOpenEggs: () => opened++);
      await tester.tap(find.byKey(const Key('plaza-hatch-chip')));
      expect(opened, 1);
    });

    testWidgets('孵化できる卵が無ければ札は出ない', (tester) async {
      await pumpPlaza(tester, found: 3);
      expect(find.byKey(const Key('plaza-hatch-chip')), findsNothing);
    });

    testWidgets('横向き（横長の画面）でも、全員の足元が広場の中に収まる', (tester) async {
      await pumpPlaza(
        tester,
        found: 12,
        screen: const Size(844, 390),
        height: 330,
      );
      expect(sprites(), findsNWidgets(12));
      for (final e in sprites().evaluate()) {
        final r = tester.getRect(find.byWidget(e.widget));
        expect(r.bottom, inInclusiveRange(0, 330));
      }
    });

    testWidgets('Mofi の読み込みに失敗したら「読み込み直す」を出す（空の広場に見せない）', (tester) async {
      await pumpPlaza(tester, found: 3, fail: true);
      expect(find.byKey(const Key('plaza-retry-chip')), findsOneWidget);
      expect(find.text('ここはMofiたちの広場'), findsNothing);
      expect(find.byKey(const Key('plaza-share')), findsNothing);
    });

    testWidgets('シェアを押すと「広場ぜんたい」「いま見えている範囲」を選べる', (tester) async {
      await pumpPlaza(tester, found: 3);
      await tester.tap(find.byKey(const Key('plaza-share')));
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('広場ぜんたい'), findsOneWidget);
      expect(find.text('いま見えている範囲'), findsOneWidget);
    });
  });
}

/// 発見済み [found] 匹（後ろほど新しい）＋未発見 [undiscovered] 匹。
List<MofiDexEntry> _entries({required int found, required int undiscovered}) {
  final result = <MofiDexEntry>[];
  var i = 0;
  for (final s in kMofiSpeciesSeed) {
    for (final shiny in const [false, true]) {
      if (i < found) {
        result.add(
          MofiDexEntry(
            species: s,
            isShiny: shiny,
            discovered: true,
            discoveredAt: DateTime(2026, 11, 1).add(Duration(hours: i)),
            obtainedCount: 1,
          ),
        );
      } else if (i < found + undiscovered) {
        result.add(
          MofiDexEntry(species: s, isShiny: shiny, discovered: false),
        );
      }
      i++;
    }
  }
  return result;
}
