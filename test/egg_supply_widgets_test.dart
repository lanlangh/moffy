import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:moffy/core/constants/economy.dart';
import 'package:moffy/core/constants/egg_supply.dart';
import 'package:moffy/core/error/failure.dart';
import 'package:moffy/core/iap/iap_models.dart';
import 'package:moffy/core/iap/iap_providers.dart';
import 'package:moffy/core/iap/iap_service.dart';
import 'package:moffy/core/observability/analytics.dart';
import 'package:moffy/core/observability/analytics_events.dart';
import 'package:moffy/core/observability/observability_providers.dart';
import 'package:moffy/core/sync/connectivity_provider.dart';
import 'package:moffy/core/sync/finalize_models.dart';
import 'package:moffy/core/theme/app_theme.dart';
import 'package:moffy/features/eggs/data/egg_odds_repository.dart';
import 'package:moffy/features/eggs/data/egg_repository.dart';
import 'package:moffy/features/eggs/data/egg_supply_repository.dart';
import 'package:moffy/features/eggs/domain/egg_models.dart';
import 'package:moffy/features/eggs/domain/egg_odds_models.dart';
import 'package:moffy/features/eggs/domain/egg_supply_models.dart';
import 'package:moffy/features/eggs/presentation/egg_odds_screen.dart';
import 'package:moffy/features/eggs/presentation/eggs_screen.dart';
import 'package:moffy/features/eggs/presentation/widgets/egg_supply_widgets.dart';
import 'package:moffy/features/eggs/presentation/widgets/get_egg_sheet.dart';
import 'package:moffy/features/paywall/presentation/paywall_screen.dart';
import 'package:moffy/features/quests/domain/quest_models.dart';
import 'package:moffy/features/quests/presentation/quests_screen.dart';
import 'package:moffy/features/quests/presentation/widgets/egg_stamp_card.dart';
import 'package:moffy/features/quests/presentation/widgets/quest_card.dart';

/// たまごの入手（1.4.0 / docs/design/EGG_ECONOMY_DESIGN.md Step 1）の画面のテスト。
///
/// 確かめること:
///   * 「たまごを手に入れる」シートは、**いま使える行だけ**を出す（加入中 / 未加入 /
///     加入を確認中 / 置き場所が無い）。使えない行を「準備中」として出さない。
///   * たまごスタンプの表示（クエストタブ）と、「連続をキープ」の言い方。
///   * 課金画面は確率をそのまま書く（「レア以上確定」と書かない）。提供割合へ進める。
///   * 提供割合のページは、読んだ表の数字を出す（読めないときは数字を出さず、再試行）。
///   * たまごタブ: 3枠とも「育成中」・空き枠からシートが開く・小さい画面でも閉じられる。
///
/// 受け取り・交換の確定はサーバー（RPC）。ここではリポジトリを差し替えて、画面の出し分けと
/// 「頼んだあとに読み直して表示が変わること」を固定する。
void main() {
  /// 入手の状態・卵の一覧・課金の状態を差し替えて、シートだけを描く。
  Future<void> pumpSheet(
    WidgetTester tester, {
    required _FakeSupply supply,
    _FakeEggs? eggs,
    bool clientPremium = false,
    bool online = true,
    Analytics? analytics,
    VoidCallback? onOpenPaywall,
    VoidCallback? onOpenOdds,
    Size surface = const Size(390, 844),
    ThemeData? theme,
  }) async {
    useSurface(tester, surface);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          eggSupplyRepositoryProvider.overrideWithValue(supply),
          eggRepositoryProvider.overrideWithValue(
            eggs ?? _FakeEggs([egg('main', slot: 1, main: true), null, null], []),
          ),
          isOnlineProvider.overrideWithValue(online),
          isPremiumProvider.overrideWithValue(clientPremium),
          if (analytics != null) analyticsProvider.overrideWithValue(analytics),
        ],
        child: MaterialApp(
          theme: theme,
          home: Scaffold(
            body: GetEggSheet(
              onOpenPaywall: onOpenPaywall ?? () {},
              onOpenOdds: onOpenOdds ?? () {},
            ),
          ),
        ),
      ),
    );
    await settle(tester);
  }

  /// シートの中の、押せるボタン（受け取る・交換する）。
  ElevatedButton buttonOf(WidgetTester tester, String label) =>
      tester.widget<ElevatedButton>(find.widgetWithText(ElevatedButton, label));

  group('「たまごを手に入れる」シート: プレミアムたまご便の行', () {
    testWidgets('加入中で届いている → 受け取れる。受け取ると「次は ◯日後」に変わる', (tester) async {
      final supply = _FakeSupply(supplyStatus(premiumActive: true, pending: 2))
        ..statusAfterChange = supplyStatus(
          premiumActive: true,
          nextAt: DateTime.now().add(const Duration(hours: 50)),
        );
      final analytics = _RecordingAnalytics();
      await pumpSheet(tester, supply: supply, analytics: analytics);

      expect(find.text('プレミアムたまご便'), findsOneWidget);
      expect(find.text('2個届いています'), findsOneWidget);
      expect(buttonOf(tester, '受け取る').onPressed, isNotNull);

      await tester.tap(find.widgetWithText(ElevatedButton, '受け取る'));
      await settle(tester);

      expect(supply.premiumClaims, 1);
      // 結果はシートの上に出る（下の画面のスナックバーはシートに隠れるため）。
      expect(find.text('たまごが2個届きました'), findsOneWidget);
      // 頼んだあとに読み直した状態で描き直される。
      expect(find.text('次は 3日後'), findsOneWidget);
      expect(find.text('受け取る'), findsNothing);

      // 計測は「どの行か」「何個か」「どこからか」だけ（レア度やポイントは載せない）。
      expect(
        analytics.propsOf(AnalyticsEvents.eggSupplyRowTapped),
        {AnalyticsProps.row: 'premium_claim'},
      );
      expect(
        analytics.propsOf(AnalyticsEvents.premiumEggsClaimed),
        {AnalyticsProps.count: 2, AnalyticsProps.source: 'egg_sheet'},
      );
      expect(
        analytics.propsOf(AnalyticsEvents.eggAcquired),
        {AnalyticsProps.eggSource: EggSources.premium, AnalyticsProps.count: 2},
      );
    });

    testWidgets('はじめての1個・上限までたまっているときは、そのことを伝える', (tester) async {
      await pumpSheet(
        tester,
        supply: _FakeSupply(
          supplyStatus(
            premiumActive: true,
            pending: EggSupply.premiumEggMaxPending,
            firstPending: true,
          ),
        ),
      );

      expect(find.text('5個届いています'), findsOneWidget);
      expect(find.text('はじめての1個は少し育った状態で届きます'), findsOneWidget);
      expect(
        find.text('ためておけるのは5個までです。受け取ると、また届きはじめます。'),
        findsOneWidget,
      );
    });

    testWidgets('加入中で待っている → 「次は ◯日後」。受け取るボタンは出ない', (tester) async {
      await pumpSheet(
        tester,
        supply: _FakeSupply(
          supplyStatus(
            premiumActive: true,
            nextAt: DateTime.now().add(const Duration(hours: 50)),
          ),
        ),
      );

      expect(find.text('次は 3日後'), findsOneWidget);
      expect(find.text('受け取る'), findsNothing);
      expect(find.textContaining('プレミアムなら'), findsNothing);
    });

    testWidgets('未加入 → 「プレミアムなら3日に1個届きます」。押すと課金画面へ', (tester) async {
      var opened = 0;
      final analytics = _RecordingAnalytics();
      await pumpSheet(
        tester,
        supply: _FakeSupply(supplyStatus()),
        analytics: analytics,
        onOpenPaywall: () => opened++,
      );

      expect(find.text('プレミアムなら3日に1個届きます'), findsOneWidget);
      expect(find.text('受け取る'), findsNothing);
      expect(find.textContaining('確認中'), findsNothing);

      await tester.tap(find.text('プレミアムなら3日に1個届きます'));
      await tester.pump();

      expect(opened, 1);
      expect(
        analytics.propsOf(AnalyticsEvents.eggSupplyRowTapped),
        {AnalyticsProps.row: 'premium_upsell'},
      );
    });

    testWidgets('端末だけ加入中（サーバーに未反映）→ 「加入を確認中です」。課金画面へは誘わない',
        (tester) async {
      var opened = 0;
      final supply = _FakeSupply(supplyStatus());
      await pumpSheet(
        tester,
        supply: supply,
        clientPremium: true,
        onOpenPaywall: () => opened++,
      );

      expect(find.text('加入を確認中です。少し時間をおいてお試しください'), findsOneWidget);
      expect(find.textContaining('プレミアムなら'), findsNothing);
      expect(find.text('受け取る'), findsNothing);

      // 「もう一度確かめる」は、サーバーの状態を読み直す。
      final before = supply.loadCalls;
      await tester.tap(find.text('もう一度確かめる'));
      await settle(tester);
      expect(supply.loadCalls, before + 1);
      expect(opened, 0);
    });
  });

  group('「たまごを手に入れる」シート: 置き場所・ジェム・スタンプ', () {
    testWidgets('育成枠も保管庫もいっぱい → 理由を出し、受け取りも交換も押せない', (tester) async {
      await pumpSheet(
        tester,
        supply: _FakeSupply(
          supplyStatus(
            stamps: 3,
            claimable: true,
            premiumActive: true,
            pending: 1,
            gems: 160,
            storageLimit: 2,
          ),
        ),
        eggs: _FakeEggs(
          [
            egg('a', slot: 1, main: true),
            egg('b', slot: 2),
            egg('c', slot: 3),
          ],
          [egg('s1'), egg('s2')],
        ),
      );

      expect(find.text(kEggStorageFullMessage), findsOneWidget);
      // 育成枠が空いていないので、「保管庫から入れる」は出さない。
      expect(find.text('保管庫から入れる'), findsNothing);
      final buttons = tester
          .widgetList<ElevatedButton>(find.byType(ElevatedButton))
          .toList();
      expect(buttons, hasLength(3)); // スタンプ・たまご便・ジェム
      for (final b in buttons) {
        expect(b.onPressed, isNull);
      }
    });

    testWidgets('ジェムが足りない → 所持と必要数、もらい方を出す。交換は押せない', (tester) async {
      await pumpSheet(tester, supply: _FakeSupply(supplyStatus(gems: 40)));

      expect(find.text('所持 40 / 必要 120'), findsOneWidget);
      expect(find.text('週クエストでジェムがもらえます'), findsOneWidget);
      expect(buttonOf(tester, '交換する').onPressed, isNull);
    });

    testWidgets('ジェムが足りる → 確かめてから交換する。所持が減って表示される', (tester) async {
      final supply = _FakeSupply(supplyStatus(gems: 160))
        ..statusAfterChange = supplyStatus(gems: 40);
      final analytics = _RecordingAnalytics();
      await pumpSheet(tester, supply: supply, analytics: analytics);

      expect(find.text('所持 160 / 必要 120'), findsOneWidget);
      expect(find.text('プレミアムたまご1個と交換できます。'), findsOneWidget);

      await tester.tap(find.widgetWithText(ElevatedButton, '交換する'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      // ジェムは減ると戻せないので、交換の前に確かめる。まだ交換していない。
      expect(find.text('ジェム120個を、プレミアムたまご1個と交換します。'), findsOneWidget);
      expect(supply.gemBuys, 0);

      await tester.tap(find.widgetWithText(TextButton, '交換する'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await settle(tester);

      expect(supply.gemBuys, 1);
      expect(find.text('プレミアムたまごが1個届きました'), findsOneWidget);
      expect(find.text('所持 40 / 必要 120'), findsOneWidget);
      expect(analytics.has(AnalyticsEvents.gemEggExchanged), isTrue);
      expect(
        analytics.propsOf(AnalyticsEvents.eggAcquired),
        {AnalyticsProps.eggSource: EggSources.gem, AnalyticsProps.count: 1},
      );
    });

    testWidgets('やり直しで「前の交換が済んでいた」と分かったら、もう一度は引いていないと伝える',
        (tester) async {
      final supply = _FakeSupply(supplyStatus(gems: 160))
        ..statusAfterChange = supplyStatus(gems: 40)
        ..gemReplayed = true;
      await pumpSheet(tester, supply: supply);

      await tester.tap(find.widgetWithText(ElevatedButton, '交換する'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.widgetWithText(TextButton, '交換する'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await settle(tester);

      expect(
        find.text('さきほどの交換は完了していました（ジェムは1回ぶんだけ使っています）'),
        findsOneWidget,
      );
      expect(find.text('プレミアムたまごが1個届きました'), findsNothing);
      expect(find.text('所持 40 / 必要 120'), findsOneWidget);
    });

    testWidgets('交換をやめると、ジェムは減らない', (tester) async {
      final supply = _FakeSupply(supplyStatus(gems: 160));
      await pumpSheet(tester, supply: supply);

      await tester.tap(find.widgetWithText(ElevatedButton, '交換する'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('やめる'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(supply.gemBuys, 0);
      expect(find.text('所持 160 / 必要 120'), findsOneWidget);
    });

    testWidgets('スタンプ 2/3 → 「あと1日で たまご1個」。受け取るボタンは出ない', (tester) async {
      await pumpSheet(tester, supply: _FakeSupply(supplyStatus(stamps: 2)));

      expect(find.text('減らせた日スタンプ'), findsOneWidget);
      expect(find.text('あと1日で たまご1個'), findsOneWidget);
      expect(tester.widget<StampDots>(find.byType(StampDots)).count, 2);
      expect(find.text('受け取る'), findsNothing);
    });

    testWidgets('スタンプがそろっているのに届いていない → 受け取れる', (tester) async {
      final supply = _FakeSupply(supplyStatus(stamps: 3, claimable: true))
        ..statusAfterChange = supplyStatus(stamps: 0);
      final analytics = _RecordingAnalytics();
      await pumpSheet(tester, supply: supply, analytics: analytics);

      expect(find.text('たまごを1個受け取れます'), findsOneWidget);
      await tester.tap(find.widgetWithText(ElevatedButton, '受け取る'));
      await settle(tester);

      expect(supply.stampClaims, 1);
      expect(find.text('たまごが1個届きました'), findsOneWidget);
      expect(find.text('あと3日で たまご1個'), findsOneWidget);
      expect(analytics.has(AnalyticsEvents.stampEggClaimed), isTrue);
    });

    testWidgets('受け取れなかったときは、理由をシートの上に出す', (tester) async {
      final supply = _FakeSupply(supplyStatus(stamps: 3, claimable: true))
        ..stampResult = const StampEggClaim(
          granted: false,
          reason: EggClaimReason.storageFull,
          eggId: null,
          stamps: 3,
          needed: 3,
        );
      await pumpSheet(tester, supply: supply);

      await tester.tap(find.widgetWithText(ElevatedButton, '受け取る'));
      await settle(tester);

      expect(find.text(kEggStorageFullMessage), findsOneWidget);
      // まだ受け取れていないので、ボタンは残る。
      expect(find.text('受け取る'), findsOneWidget);
    });

    testWidgets('通信に失敗したときは、その案内を出す（落ちない）', (tester) async {
      final supply = _FakeSupply(supplyStatus(premiumActive: true, pending: 1))
        ..failure = const NetworkFailure('接続してからもう一度お試しください');
      await pumpSheet(tester, supply: supply);

      await tester.tap(find.widgetWithText(ElevatedButton, '受け取る'));
      await settle(tester);

      expect(find.text('接続してからもう一度お試しください'), findsOneWidget);
    });
  });

  group('「たまごを手に入れる」シート: 並べる行', () {
    testWidgets('保管庫にたまごがあり育成枠が空いているときだけ、「保管庫から入れる」を出す',
        (tester) async {
      final eggs = _FakeEggs(
        [egg('main', slot: 1, main: true), null, null],
        [egg('stored', points: 60, source: EggSources.premium)],
      );
      final analytics = _RecordingAnalytics();
      await pumpSheet(
        tester,
        supply: _FakeSupply(supplyStatus()),
        eggs: eggs,
        analytics: analytics,
      );

      expect(find.text('保管庫から入れる'), findsOneWidget);
      // プレミアムたまごには目印が付く。
      expect(find.byType(PremiumEggBadge), findsOneWidget);

      await tester.tap(find.text('60pt'));
      await settle(tester);

      expect(eggs.movedToIncubator, ['stored>2']);
      expect(find.text('育成枠にセットしました'), findsOneWidget);
      // 保管庫が空になったので、行は消える。
      expect(find.text('保管庫から入れる'), findsNothing);
      expect(
        analytics.propsOf(AnalyticsEvents.eggSupplyRowTapped),
        {AnalyticsProps.row: 'storage'},
      );
    });

    testWidgets('保管庫が空なら「保管庫から入れる」は出さない', (tester) async {
      await pumpSheet(tester, supply: _FakeSupply(supplyStatus()));
      expect(find.text('保管庫から入れる'), findsNothing);
    });

    testWidgets('「準備中」の行は無い。提供割合へ進める', (tester) async {
      var opened = 0;
      await pumpSheet(
        tester,
        supply: _FakeSupply(supplyStatus()),
        onOpenOdds: () => opened++,
      );

      expect(find.text('たまごを手に入れる'), findsOneWidget);
      expect(find.textContaining('準備中'), findsNothing);
      expect(find.textContaining('Coming soon'), findsNothing);

      await tester.tap(find.text('提供割合を見る'));
      await tester.pump();
      expect(opened, 1);
    });

    testWidgets('状況が読めないときは、見本の数で埋めずに読み直しを出す', (tester) async {
      final supply = _FakeSupply(supplyStatus())..failLoad = true;
      await pumpSheet(tester, supply: supply);

      expect(
        find.text('たまごの状況を読み込めませんでした。通信環境を確認してください。'),
        findsOneWidget,
      );
      expect(find.text('減らせた日スタンプ'), findsNothing);
      expect(find.text('ジェムで交換'), findsNothing);
      // 提供割合は、状況が読めなくても開ける。
      expect(find.text('提供割合を見る'), findsOneWidget);

      supply.failLoad = false;
      await tester.tap(find.text('もう一度読み込む'));
      await settle(tester);
      expect(find.text('減らせた日スタンプ'), findsOneWidget);
    });

    testWidgets('オフラインでは受け取りも交換も押せず、理由を出す', (tester) async {
      await pumpSheet(
        tester,
        supply: _FakeSupply(
          supplyStatus(premiumActive: true, pending: 1, gems: 160),
        ),
        online: false,
      );

      expect(find.text('オフラインです。受け取りと交換は、接続するとできます。'), findsOneWidget);
      expect(buttonOf(tester, '受け取る').onPressed, isNull);
      expect(buttonOf(tester, '交換する').onPressed, isNull);
    });

    testWidgets('幅の狭い端末（320）でも、行がはみ出さない', (tester) async {
      // はみ出すと描画エラーでこのテストが落ちる。一番行が多い並び（4行とも・ボタン3つ）で描く。
      await pumpSheet(
        tester,
        supply: _FakeSupply(
          supplyStatus(
            stamps: 3,
            claimable: true,
            premiumActive: true,
            pending: 5,
            firstPending: true,
            gems: 160,
          ),
        ),
        eggs: _FakeEggs(
          [egg('main', slot: 1, main: true), null, null],
          [egg('s1'), egg('s2'), egg('s3')],
        ),
        surface: const Size(320, 568),
      );

      expect(find.text('保管庫から入れる'), findsOneWidget);
      expect(find.text('ジェムで交換'), findsOneWidget);
    });
  });

  // アプリのテーマは ElevatedButton の最小幅を「横いっぱい」にしている（app_theme.dart）。
  // 横並び（Row）の中のボタンは、幅を決め直していないと描かれず、押せない（1.3.0 までの
  // クエストの「受け取る」がそうだった）。素の MaterialApp で描くテストでは気づけないので、
  // ここだけアプリのテーマで描く。
  group('アプリのテーマでもボタンが描かれる', () {
    testWidgets('シートの「受け取る」「交換する」は、文字に合った幅で描かれて押せる', (tester) async {
      final supply = _FakeSupply(
        supplyStatus(
          stamps: 3,
          claimable: true,
          premiumActive: true,
          pending: 1,
          gems: 160,
        ),
      );
      await pumpSheet(
        tester,
        supply: supply,
        clientPremium: true,
        theme: AppTheme.light,
      );

      // スタンプ・たまご便・ジェムの3つ。
      final buttons = find.byType(ElevatedButton);
      expect(buttons, findsNWidgets(3));
      final sheetWidth = tester.getSize(find.byType(GetEggSheet)).width;
      for (var i = 0; i < 3; i++) {
        final size = tester.getSize(buttons.at(i));
        expect(size.width.isFinite, isTrue);
        expect(size.width, lessThan(sheetWidth / 2));
        expect(size.height, greaterThanOrEqualTo(44));
      }

      // 1つめ（スタンプ）を押すと、受け取りが呼ばれる。
      await tester.tap(buttons.first);
      await settle(tester);
      expect(supply.stampClaims, 1);
    });

    testWidgets('横並びの中の SupplyActionButton（スタンプのカード・たまご便の案内で使う）',
        (tester) async {
      var pressed = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: Scaffold(
            body: Row(
              children: [
                const Expanded(child: Text('たまごが1個届いています')),
                SupplyActionButton(label: '受け取る', onPressed: () => pressed++),
              ],
            ),
          ),
        ),
      );

      final button = find.widgetWithText(ElevatedButton, '受け取る');
      final size = tester.getSize(button);
      expect(size.width.isFinite, isTrue);
      expect(size.width, lessThan(200));
      expect(size.height, greaterThanOrEqualTo(44));
      await tester.tap(button);
      expect(pressed, 1);
    });
  });

  group('スタンプの丸', () {
    testWidgets('必要な数が多いときは、丸ではなく数字で出す（横にはみ出さない）', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                StampDots(count: 2, needed: 3),
                StampDots(count: 4, needed: 7),
              ],
            ),
          ),
        ),
      );

      expect(find.text('4 / 7'), findsOneWidget);
      expect(find.text('2 / 3'), findsNothing);
    });
  });

  group('たまごスタンプのカード（クエストタブ）', () {
    Future<void> pumpCard(WidgetTester tester, _FakeSupply supply) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            eggSupplyRepositoryProvider.overrideWithValue(supply),
            eggRepositoryProvider.overrideWithValue(
              _FakeEggs([egg('main', slot: 1, main: true), null, null], []),
            ),
            isOnlineProvider.overrideWithValue(true),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: Padding(
                padding: EdgeInsets.all(16),
                child: EggStampCard(),
              ),
            ),
          ),
        ),
      );
      await settle(tester);
    }

    testWidgets('2/3 → 丸が2つ塗られ、「あと1日で たまご1個」と説明が出る', (tester) async {
      await pumpCard(tester, _FakeSupply(supplyStatus(stamps: 2)));

      expect(find.text('たまごスタンプ'), findsOneWidget);
      expect(find.text('あと1日で たまご1個'), findsOneWidget);
      expect(tester.widget<StampDots>(find.byType(StampDots)).count, 2);
      expect(tester.widget<StampDots>(find.byType(StampDots)).needed, 3);
      // 説明の数は、サーバーの返事（必要な数）から書く。
      expect(find.text(eggStampExplanation(3)), findsOneWidget);
      expect(find.text('受け取る'), findsNothing);
    });

    testWidgets('そろっているのに届いていないときだけ、受け取るボタンが出る', (tester) async {
      final supply = _FakeSupply(supplyStatus(stamps: 3, claimable: true))
        ..statusAfterChange = supplyStatus(stamps: 0);
      await pumpCard(tester, supply);

      expect(find.text('たまごを1個受け取れます'), findsOneWidget);
      await tester.tap(find.text('受け取る'));
      await settle(tester);

      expect(supply.stampClaims, 1);
      expect(find.text('たまごが1個届きました'), findsOneWidget); // 画面の下の案内
      expect(find.text('あと3日で たまご1個'), findsOneWidget);
      expect(find.text('受け取る'), findsNothing);

      // 案内（スナックバー）が消えるまで流す。
      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('置き場所が無くて受け取れないときは、理由を出す', (tester) async {
      final supply = _FakeSupply(supplyStatus(stamps: 3, claimable: true))
        ..stampResult = const StampEggClaim(
          granted: false,
          reason: EggClaimReason.storageFull,
          eggId: null,
          stamps: 3,
          needed: 3,
        );
      await pumpCard(tester, supply);

      await tester.tap(find.text('受け取る'));
      await settle(tester);

      expect(find.text(kEggStorageFullMessage), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('数が読めないあいだは、説明だけを出す（見本の数で埋めない）', (tester) async {
      await pumpCard(tester, _FakeSupply(supplyStatus())..failLoad = true);

      expect(find.text('たまごスタンプ'), findsOneWidget);
      expect(find.byType(StampDots), findsNothing);
      expect(find.text(eggStampExplanation(null)), findsOneWidget);
      expect(find.textContaining('あと'), findsNothing);
    });
  });

  group('クエストタブ', () {
    testWidgets('「連続をキープ」の未達は「昨日の結果で決まります」（「今日まだ」と出さない）',
        (tester) async {
      const quest = Quest(
        id: 'daily_streak_keep',
        kind: QuestKind.daily,
        title: '連続をキープ',
        condition: QuestCondition(type: QuestConditionType.streakKeep, target: 1),
        reward: QuestReward(points: 20),
        progress: 0,
        isCompleted: false,
        rewardGranted: false,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: QuestCard(quest: quest, onClaim: () {}, claiming: false),
          ),
        ),
      );

      expect(find.text(kStreakKeepPendingLabel), findsOneWidget);
      expect(find.textContaining('今日まだ'), findsNothing);
    });

    testWidgets('たまごスタンプが出て、「準備中」「今日まだ」は出ない（モック）', (tester) async {
      await tester.pumpWidget(
        const ProviderScope(child: MaterialApp(home: QuestsScreen())),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('たまごスタンプ'), findsOneWidget);
      // モックの見本は 2/3。
      expect(find.text('あと1日で たまご1個'), findsOneWidget);
      expect(find.textContaining('準備中'), findsNothing);
      expect(find.textContaining('今日まだ'), findsNothing);
    });
  });

  group('課金画面（プレミアムたまご便の書き方）', () {
    Future<void> pumpPaywall(
      WidgetTester tester, {
      Analytics? analytics,
      bool withRouter = false,
    }) async {
      // 画面の下のほうまで一度に描く（一覧は見えている分しか作られないため）。
      useSurface(tester, const Size(430, 3000));
      final overrides = <Override>[
        offeringsProvider.overrideWith((ref) async => _offerings),
        isOnlineProvider.overrideWithValue(true),
        isPremiumProvider.overrideWithValue(false),
        if (analytics != null) analyticsProvider.overrideWithValue(analytics),
      ];
      await tester.pumpWidget(
        ProviderScope(
          overrides: overrides,
          child: withRouter
              ? MaterialApp.router(
                  routerConfig: GoRouter(
                    routes: [
                      GoRoute(
                        path: '/',
                        builder: (_, __) => const PaywallScreen(),
                      ),
                      GoRoute(
                        path: EggOddsScreen.routePath,
                        builder: (_, state) => EggOddsScreen(
                          source: state.uri.queryParameters['source'],
                        ),
                      ),
                    ],
                  ),
                )
              : const MaterialApp(home: PaywallScreen()),
        ),
      );
      await settle(tester);
    }

    testWidgets('確率をそのまま書く（題名・SSR の確率と倍率・4つの割合・注意書き）', (tester) async {
      await pumpPaywall(tester);

      expect(find.text('プレミアムたまごが3日に1個届く'), findsOneWidget);
      expect(
        find.text('SSR が出る確率 7.4%（ふつうのたまごの約7.6倍）'),
        findsOneWidget,
      );
      expect(find.text('プレミアムたまごから生まれる Mofi の割合'), findsOneWidget);
      for (final percent in EggSupply.premiumMofiPercentLabels) {
        expect(find.text('$percent%'), findsOneWidget);
      }
      for (final label in EggOdds.mofiRarityLabels) {
        expect(find.text(label), findsOneWidget);
      }
      expect(find.text('・受け取らずにためておけるのは5個まで'), findsOneWidget);
      expect(find.text('・届いたたまごは、たまごタブで受け取ります'), findsOneWidget);
      expect(find.text('・育成枠と保管庫がいっぱいのときは届きません'), findsOneWidget);
      expect(find.text('・はじめての1個は少し育った状態で届きます'), findsOneWidget);
    });

    testWidgets('「レア以上確定」「準備中」とは書かない。提供割合のリンクがある', (tester) async {
      await pumpPaywall(tester);

      // 確定しているのは卵のレア度で、生まれる Mofi の34%はコモン。
      expect(find.textContaining('確定'), findsNothing);
      expect(find.textContaining('準備中'), findsNothing);
      expect(find.textContaining('プレミアム卵を解放'), findsNothing);
      expect(find.text('提供割合を見る'), findsOneWidget);
    });

    testWidgets('自動更新サブスクの表記（3.1.2）は残っている', (tester) async {
      await pumpPaywall(tester);

      expect(find.textContaining('自動更新されます'), findsOneWidget);
      expect(find.textContaining('いつでもキャンセル可能です'), findsOneWidget);
      expect(find.text('¥4,800'), findsOneWidget); // ストアの実額
      expect(find.text('¥480'), findsOneWidget);
      expect(find.text('購入を復元'), findsOneWidget);
      expect(find.text('利用規約'), findsOneWidget);
      expect(find.text('プライバシーポリシー'), findsOneWidget);
    });

    testWidgets('「提供割合を見る」から、提供割合のページへ進める', (tester) async {
      final analytics = _RecordingAnalytics();
      await pumpPaywall(tester, analytics: analytics, withRouter: true);

      await tester.tap(find.text('提供割合を見る'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await settle(tester);

      expect(find.text('たまご1個あたりの Mofi の割合'), findsOneWidget);
      expect(
        analytics.propsOf(AnalyticsEvents.eggOddsViewed),
        {AnalyticsProps.source: 'paywall'},
      );
    });
  });

  group('提供割合のページ', () {
    Future<void> pumpOdds(
      WidgetTester tester,
      _FixedOdds repo, {
      Analytics? analytics,
      String? source,
    }) async {
      useSurface(tester, const Size(430, 3000));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            eggOddsRepositoryProvider.overrideWithValue(repo),
            if (analytics != null)
              analyticsProvider.overrideWithValue(analytics),
          ],
          child: MaterialApp(home: EggOddsScreen(source: source)),
        ),
      );
      await settle(tester);
    }

    testWidgets('読んだ表から、たまご1個あたりの割合を計算して出す', (tester) async {
      final analytics = _RecordingAnalytics();
      await pumpOdds(
        tester,
        _FixedOdds(EggOddsTable.sample),
        analytics: analytics,
        source: EggOddsSource.eggSheet,
      );

      expect(find.text('提供割合'), findsOneWidget);
      expect(find.text('たまご1個あたりの Mofi の割合'), findsOneWidget);
      expect(find.text('たまごのレア度の割合'), findsOneWidget);
      expect(find.text('たまごのレア度ごとの Mofi の割合'), findsOneWidget);
      // ふつうのたまご: 73.2 / 21.3 / 4.5 / 0.97。プレミアムたまご: 34.0 / 39.5 / 19.1 / 7.4。
      for (final percent in [
        ...EggSupply.standardMofiPercentLabels,
        ...EggSupply.premiumMofiPercentLabels,
      ]) {
        expect(find.text('$percent%'), findsOneWidget);
      }
      expect(
        find.text('プレミアムたまごから SSR が生まれる割合は、ふつうのたまごの約7.6倍です。'),
        findsOneWidget,
      );
      expect(
        find.text('どのたまごでも、生まれた Mofi は 2.0% の割合で色違いになります。'),
        findsOneWidget,
      );
      expect(find.textContaining('確定'), findsNothing);
      expect(
        analytics.propsOf(AnalyticsEvents.eggOddsViewed),
        {AnalyticsProps.source: 'egg_sheet'},
      );
    });

    testWidgets('サーバーの値が違えば、その値で出す（アプリ内の数字を出していない）', (tester) async {
      await pumpOdds(
        tester,
        _FixedOdds(
          const EggOddsTable(
            standardEggs: EggSupply.standardEggRates,
            premiumEggs: EggRarityRates(
              normal: 0,
              rare: 0.2,
              epic: 0.5,
              legend: 0.3,
            ),
            dropTables: EggSupply.dropTables,
            shinyRate: 0.05,
          ),
        ),
      );

      // SSR = 0.2×0.02 + 0.5×0.08 + 0.3×0.20 = 10.4%。ふつうは 0.974% なので約10.7倍。
      expect(find.text('10.4%'), findsOneWidget);
      expect(find.text('7.4%'), findsNothing);
      expect(
        find.text('プレミアムたまごから SSR が生まれる割合は、ふつうのたまごの約10.7倍です。'),
        findsOneWidget,
      );
      expect(
        find.text('どのたまごでも、生まれた Mofi は 5.0% の割合で色違いになります。'),
        findsOneWidget,
      );
    });

    testWidgets('読めないときは数字を出さず、再試行で読み直す', (tester) async {
      final repo = _FixedOdds(null);
      await pumpOdds(tester, repo);

      expect(
        find.text('提供割合を読み込めませんでした。通信環境を確認してもう一度お試しください。'),
        findsOneWidget,
      );
      // アプリ内の数字で代用しない。
      expect(find.text('7.4%'), findsNothing);
      expect(find.text('たまご1個あたりの Mofi の割合'), findsNothing);

      repo.table = EggOddsTable.sample;
      await tester.tap(find.text('もう一度'));
      await settle(tester);

      expect(repo.calls, 2);
      expect(find.text('7.4%'), findsOneWidget);
    });
  });

  group('たまごタブ', () {
    Future<void> pumpEggs(
      WidgetTester tester, {
      required _FakeEggs eggs,
      required _FakeSupply supply,
      Analytics? analytics,
      bool smallPhone = false,
    }) async {
      if (smallPhone) {
        // iPhone SE 相当の幅に、ノッチ付き端末のステータスバー(47)とホームバー(34)。
        useSurface(tester, const Size(375, 667), top: 47, bottom: 34);
      } else {
        useSurface(tester, const Size(390, 844));
      }
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            eggRepositoryProvider.overrideWithValue(eggs),
            eggSupplyRepositoryProvider.overrideWithValue(supply),
            isOnlineProvider.overrideWithValue(true),
            isPremiumProvider.overrideWithValue(false),
            if (analytics != null)
              analyticsProvider.overrideWithValue(analytics),
          ],
          child: const MaterialApp(home: EggsScreen()),
        ),
      );
      // 卵は揺れ続けるので pumpAndSettle は使えない（終わらない）。時間を指定して回す。
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
    }

    testWidgets('育成枠の卵は3つとも「育成中」。ホームに出ている卵の目印は1つだけ', (tester) async {
      await pumpEggs(
        tester,
        eggs: _FakeEggs(
          [
            egg('a', slot: 1, main: true),
            egg('b', slot: 2, source: EggSources.premium),
            egg('c', slot: 3),
          ],
          [],
        ),
        supply: _FakeSupply(supplyStatus()),
      );

      expect(find.text('育成中'), findsNWidgets(3));
      expect(find.text('待機中'), findsNothing);
      expect(find.byType(MainEggBadge), findsOneWidget);
      // プレミアムたまごの目印（たまご便の案内は出ていないので、枠の1つだけ）。
      expect(find.byType(PremiumEggBadge), findsOneWidget);
      // 常設の入口。
      expect(find.text('たまごを手に入れる'), findsOneWidget);
    });

    testWidgets('たまご便が届いていると案内が出て、その場で受け取れる', (tester) async {
      final supply = _FakeSupply(supplyStatus(premiumActive: true, pending: 2))
        ..statusAfterChange = supplyStatus(
          premiumActive: true,
          nextAt: DateTime.now().add(const Duration(hours: 72)),
        );
      final analytics = _RecordingAnalytics();
      await pumpEggs(
        tester,
        eggs: _FakeEggs([egg('a', slot: 1, main: true), null, null], []),
        supply: supply,
        analytics: analytics,
      );

      expect(find.text('プレミアムたまごが2個届いています'), findsOneWidget);
      await tester.tap(find.text('受け取る'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(supply.premiumClaims, 1);
      expect(find.text('たまごが2個届きました'), findsOneWidget);
      // 受け取ったら、案内は消える。
      expect(find.text('プレミアムたまごが2個届いています'), findsNothing);
      expect(
        analytics.propsOf(AnalyticsEvents.premiumEggsClaimed),
        {AnalyticsProps.count: 2, AnalyticsProps.source: 'eggs_tab'},
      );

      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('未加入のときは、たまご便の案内を出さない', (tester) async {
      await pumpEggs(
        tester,
        eggs: _FakeEggs([egg('a', slot: 1, main: true), null, null], []),
        supply: _FakeSupply(supplyStatus()),
      );
      expect(find.textContaining('届いています'), findsNothing);
      expect(find.text('受け取る'), findsNothing);
    });

    testWidgets('空き枠を押すと「たまごを手に入れる」が開く', (tester) async {
      final supply = _FakeSupply(supplyStatus());
      final analytics = _RecordingAnalytics();
      await pumpEggs(
        tester,
        eggs: _FakeEggs([egg('a', slot: 1, main: true), null, null], []),
        supply: supply,
        analytics: analytics,
      );
      expect(find.text('空き'), findsNWidgets(2));
      final before = supply.loadCalls;

      await tester.tap(find.text('空き').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));

      expect(find.byType(GetEggSheet), findsOneWidget);
      // 開くたびに読み直す（「次は ◯日後」やスタンプの数は、時間がたつと変わる）。
      expect(supply.loadCalls, greaterThan(before));
      expect(
        analytics.propsOf(AnalyticsEvents.eggSupplySheetOpened),
        {AnalyticsProps.source: 'slot'},
      );
    });

    testWidgets('卵が1つも無いときは、入手の案内から「たまごを手に入れる」を開ける', (tester) async {
      final analytics = _RecordingAnalytics();
      await pumpEggs(
        tester,
        eggs: _FakeEggs([null, null, null], []),
        supply: _FakeSupply(supplyStatus()),
        analytics: analytics,
      );

      expect(find.text('まだ卵がありません'), findsOneWidget);
      expect(find.text('減らせた日スタンプやクエストで、たまごが手に入ります。'), findsOneWidget);

      await tester.tap(find.text('たまごを手に入れる'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));

      expect(find.byType(GetEggSheet), findsOneWidget);
      expect(
        analytics.propsOf(AnalyticsEvents.eggSupplySheetOpened),
        {AnalyticsProps.source: 'empty_state'},
      );
    });

    testWidgets('小さい iPhone でも、シートの上に余白が残り「閉じる」で閉じられる', (tester) async {
      // 一番背が高くなる並び（保管庫の行つき・ボタン3つ）。画面より高いので中身はスクロールになる。
      await pumpEggs(
        tester,
        eggs: _FakeEggs(
          [egg('a', slot: 1, main: true), null, null],
          [egg('s1'), egg('s2')],
        ),
        supply: _FakeSupply(
          supplyStatus(
            stamps: 3,
            claimable: true,
            premiumActive: true,
            pending: 5,
            firstPending: true,
            gems: 160,
          ),
        ),
        smallPhone: true,
      );

      await tester.tap(find.text('たまごを手に入れる'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(GetEggSheet), findsOneWidget);

      // シートの上端はステータスバー(47)より十分下＝外側をタップできる余白が残る。
      final top = tester.getTopLeft(find.byType(GetEggSheet)).dy;
      expect(top, greaterThanOrEqualTo(47 + 40));
      // 「閉じる」もステータスバーの下にある。
      final close = tester.getTopLeft(find.byTooltip('閉じる')).dy;
      expect(close, greaterThan(47));

      await tester.tap(find.byTooltip('閉じる'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(GetEggSheet), findsNothing);
      expect(find.text('育成枠'), findsOneWidget); // 元の画面に戻っている
    });
  });
}

/// 画面の大きさ（論理ピクセル）と、上下の安全領域を決める。
void useSurface(
  WidgetTester tester,
  Size logical, {
  double top = 0,
  double bottom = 0,
}) {
  const ratio = 2.0;
  tester.view.physicalSize = logical * ratio;
  tester.view.devicePixelRatio = ratio;
  if (top > 0 || bottom > 0) {
    final padding = FakeViewPadding(top: top * ratio, bottom: bottom * ratio);
    tester.view.padding = padding;
    tester.view.viewPadding = padding;
  }
  addTearDown(tester.view.reset);
}

/// 読み込み・受け取りの待ち（通信は無いので、順番に処理が進むだけ）を流して描き直す。
Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  await tester.pump(const Duration(milliseconds: 50));
}

/// テスト用の卵。[slot] があれば育成枠、無ければ保管庫。
Egg egg(
  String id, {
  int? slot,
  bool main = false,
  int points = 150,
  String source = EggSources.stamp,
}) =>
    Egg(
      id: id,
      rarity: EggRarity.normal,
      growthPoints: points,
      location: slot == null ? EggLocation.storage : EggLocation.incubating,
      slotIndex: slot,
      isActive: main,
      acquiredSource: source,
    );

/// テスト用の「入手の状態」。既定は未加入・スタンプ 2/3・ジェム 40。
EggSupplyStatus supplyStatus({
  int stamps = 2,
  bool claimable = false,
  bool premiumActive = false,
  int pending = 0,
  bool firstPending = false,
  DateTime? nextAt,
  int gems = 40,
  int storageLimit = 20,
}) =>
    EggSupplyStatus(
      stamps: StampStatus(
        count: stamps,
        needed: EggSupply.stampsRequired,
        claimable: claimable,
      ),
      premium: PremiumEggStatus(
        active: premiumActive,
        pending: pending,
        maxPending: EggSupply.premiumEggMaxPending,
        intervalHours: EggSupply.premiumEggIntervalHours,
        nextAt: nextAt,
        firstEggPoints: EggSupply.premiumFirstEggPoints,
        firstPending: firstPending,
      ),
      gems: GemEggStatus(balance: gems, eggCost: EggSupply.gemEggCost),
      welcomeGranted: 0,
      storageCount: 0,
      storageLimit: storageLimit,
    );

const _offerings = IapOfferings(
  plans: [
    PlanOffer(
      productId: 'premium_yearly',
      packageId: 'annual',
      period: BillingPeriod.annual,
      priceString: '¥4,800',
      priceAmount: 4800,
      currencyCode: 'JPY',
      trialEligibility: TrialEligibility.ineligible,
    ),
    PlanOffer(
      productId: 'premium_monthly',
      packageId: 'monthly',
      period: BillingPeriod.monthly,
      priceString: '¥480',
      priceAmount: 480,
      currencyCode: 'JPY',
      trialEligibility: TrialEligibility.ineligible,
    ),
  ],
);

/// たまごの入手のフェイク。
///
/// [status] をそのまま返す。受け取り・交換が通ると、[statusAfterChange]（あれば）に
/// 切り替える（サーバーが状態を進めたことを模す）。
class _FakeSupply implements EggSupplyRepository {
  _FakeSupply(this.status);

  EggSupplyStatus status;

  /// 受け取り・交換が通ったあとの状態。
  EggSupplyStatus? statusAfterChange;

  /// true のあいだ、状態の読み込みは失敗する。
  bool failLoad = false;

  /// 入っていれば、受け取り・交換はこの失敗を投げる（通信の失敗を模す）。
  Failure? failure;

  /// 入っていれば、スタンプの受け取りはこの返事を返す（受け取れなかった返事を模す）。
  StampEggClaim? stampResult;

  int loadCalls = 0;
  int stampClaims = 0;
  int premiumClaims = 0;
  int gemBuys = 0;

  /// true なら、ジェム交換は「この番号の交換は前に済んでいた」と返す。
  bool gemReplayed = false;

  void _advance() {
    final failed = failure;
    if (failed != null) throw failed;
    final next = statusAfterChange;
    if (next != null) status = next;
  }

  @override
  Future<EggSupplyStatus> loadStatus() async {
    loadCalls++;
    if (failLoad) throw const NetworkFailure('接続してからもう一度お試しください');
    return status;
  }

  @override
  Future<StampEggClaim> claimStampEgg() async {
    stampClaims++;
    final fixed = stampResult;
    if (fixed != null) return fixed;
    _advance();
    return const StampEggClaim(
      granted: true,
      reason: EggClaimReason.granted,
      eggId: 'egg-stamp',
      stamps: 0,
      needed: EggSupply.stampsRequired,
    );
  }

  @override
  Future<PremiumEggClaim> claimPremiumEggs() async {
    premiumClaims++;
    final before = status.premium;
    _advance();
    return PremiumEggClaim(
      granted: before.pending,
      eggIds: [for (var i = 0; i < before.pending; i++) 'egg-premium-$i'],
      firstEgg: before.firstPending,
      reason: EggClaimReason.granted,
      pending: 0,
      nextAt: status.premium.nextAt,
    );
  }

  @override
  Future<GemEggPurchase> buyPremiumEgg({required String requestId}) async {
    gemBuys++;
    final cost = status.gems.eggCost;
    _advance();
    return GemEggPurchase(
      granted: true,
      reason: EggClaimReason.granted,
      eggId: 'egg-gem',
      gemBalance: status.gems.balance,
      cost: cost,
      replayed: gemReplayed,
    );
  }
}

/// 卵の一覧のフェイク。育成枠3つ（[slots]）と保管庫（[storage]）をそのまま返す。
/// 「育成枠に入れる」だけ動く（保管庫から、空いている枠へ）。
class _FakeEggs implements EggRepository {
  _FakeEggs(this.slots, this.storage);

  final List<Egg?> slots;
  final List<Egg> storage;

  /// 「育成枠に入れる」の呼び出し（`卵のid>枠番号`）。
  final List<String> movedToIncubator = [];

  @override
  Future<EggsState> loadEggs(EconomyParams params) async => EggsState(
        incubatorSlots: List.of(slots),
        storage: List.of(storage),
        pooledPoints: 0,
        isOffline: false,
        params: params,
      );

  @override
  Future<EnsureFirstEggResult> ensureFirstEgg() async =>
      EnsureFirstEggResult.notGranted;

  @override
  Future<void> moveToIncubator({
    required String eggId,
    required int slotIndex,
  }) async {
    movedToIncubator.add('$eggId>$slotIndex');
    final index = storage.indexWhere((e) => e.id == eggId);
    final moved = storage.removeAt(index);
    slots[slotIndex - 1] = moved.copyWith(
      location: EggLocation.incubating,
      slotIndex: slotIndex,
    );
  }

  @override
  Future<void> setActiveEgg(String eggId) => throw UnimplementedError();

  @override
  Future<void> moveToStorage(String eggId) => throw UnimplementedError();

  @override
  Future<HatchResult> hatch(String eggId) => throw UnimplementedError();
}

/// 提供割合のフェイク。[table] が null のあいだは読み込みに失敗する。
class _FixedOdds implements EggOddsRepository {
  _FixedOdds(this.table);

  EggOddsTable? table;
  int calls = 0;

  @override
  Future<EggOddsTable> load() async {
    calls++;
    final current = table;
    if (current == null) {
      throw const ServerFailure('提供割合を読み込めませんでした');
    }
    return current;
  }
}

/// 送られた計測（イベント名とプロパティ）を記録する。
class _RecordingAnalytics implements Analytics {
  final List<({String event, Map<String, Object>? props})> calls = [];

  bool has(String event) => calls.any((c) => c.event == event);

  /// [event] が最後に送られたときのプロパティ（送られていなければ null）。
  Map<String, Object>? propsOf(String event) {
    Map<String, Object>? found;
    for (final call in calls) {
      if (call.event == event) found = call.props;
    }
    return found;
  }

  @override
  void capture(String event, {Map<String, Object>? properties}) =>
      calls.add((event: event, props: properties));

  @override
  void identifyAnonymous(String anonymousUserId) {}

  @override
  void reset() {}
}
