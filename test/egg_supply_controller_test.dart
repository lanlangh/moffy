import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moffy/core/constants/economy.dart';
import 'package:moffy/core/constants/egg_supply.dart';
import 'package:moffy/core/error/failure.dart';
import 'package:moffy/core/iap/iap_providers.dart';
import 'package:moffy/core/sync/finalize_models.dart';
import 'package:moffy/features/eggs/data/egg_repository.dart';
import 'package:moffy/features/eggs/data/egg_supply_repository.dart';
import 'package:moffy/features/eggs/domain/egg_models.dart';
import 'package:moffy/features/eggs/domain/egg_supply_models.dart';
import 'package:moffy/features/eggs/presentation/egg_supply_controller.dart';
import 'package:moffy/features/eggs/presentation/eggs_controller.dart';

/// たまごの入手の状態管理（[EggSupplyController]）の「読み直し」のテスト（1.4.0）。
///
/// 受け取り・交換の確定はサーバー。アプリは頼んだあとに読み直すだけなので、
/// 読み直しが抜けると「買ったのに案内が出ない」「受け取ったのにボタンが残る」になる。
/// 確かめること:
///   * 課金の状態が変わったら読み直す（購入してたまごタブに戻った直後）。
///   * サーバーがまだ加入を知らないときは、少しおいてもう一度だけ読み直す。
///   * 受け取りの返事が届かなかったときは、読み直してから失敗を伝える。
///   * 読み直しにも失敗したら、いまの表示を残す（エラー画面にしない）。
///   * 遅れて届いた古い返事で、新しい状態を上書きしない。
///   * ジェム交換は「1回ぶんの番号」をつけて頼む。返事が届かなかった交換をやり直すときは
///     同じ番号を送る（サーバーが同じ1回として扱い、二重に引かない）。
void main() {
  /// テストから切り替える「課金の状態」（[isPremiumProvider] の代わり）。
  final premiumFlag = StateProvider<bool>((ref) => false);

  ProviderContainer containerWith(
    _FakeSupply supply, {
    _FakeEggs? eggs,
    DateTime Function()? clock,
  }) {
    final container = ProviderContainer(
      overrides: [
        eggSupplyRepositoryProvider.overrideWithValue(supply),
        eggRepositoryProvider.overrideWithValue(eggs ?? _FakeEggs()),
        isPremiumProvider.overrideWith((ref) => ref.watch(premiumFlag)),
        if (clock != null) eggSupplyClockProvider.overrideWithValue(clock),
      ],
    );
    // 画面が開いているあいだと同じように、読み続ける相手を1つ置く。
    container.listen(eggSupplyControllerProvider, (_, __) {});
    return container;
  }

  EggSupplyStatus valueOf(ProviderContainer container) =>
      container.read(eggSupplyControllerProvider).requireValue;

  group('課金の状態が変わったとき', () {
    test('加入に変わったら読み直す（サーバーも加入を知っていれば、それで終わり）', () async {
      final supply = _FakeSupply(supplyStatus());
      final container = containerWith(supply);
      addTearDown(container.dispose);

      await container.read(eggSupplyControllerProvider.future);
      expect(supply.loadCalls, 1);
      expect(valueOf(container).premium.active, isFalse);

      // 購入が通った: サーバーは加入を知っていて、はじめての1個が届いている。
      supply.status = supplyStatus(premiumActive: true, pending: 1);
      container.read(premiumFlag.notifier).state = true;
      await pumpEventQueue();

      expect(supply.loadCalls, 2);
      expect(valueOf(container).premium.active, isTrue);
      expect(valueOf(container).premium.pending, 1);
    });

    test('課金の状態が変わらなければ読み直さない', () async {
      final supply = _FakeSupply(supplyStatus());
      final container = containerWith(supply);
      addTearDown(container.dispose);

      await container.read(eggSupplyControllerProvider.future);
      container.read(premiumFlag.notifier).state = false;
      await pumpEventQueue();

      expect(supply.loadCalls, 1);
    });

    testWidgets('サーバーがまだ加入を知らなければ、少しおいてもう一度だけ読み直す', (tester) async {
      final supply = _FakeSupply(supplyStatus());
      final container = containerWith(supply);

      await container.read(eggSupplyControllerProvider.future);
      expect(supply.loadCalls, 1);

      // 購入が通った直後: ストアからの通知がまだサーバーに届いていない。
      container.read(premiumFlag.notifier).state = true;
      await tester.pump(const Duration(milliseconds: 1));
      expect(supply.loadCalls, 2);
      expect(valueOf(container).premium.active, isFalse);

      // 待っているあいだに、サーバーが加入を知った。
      supply.status = supplyStatus(premiumActive: true, pending: 1);
      await tester.pump(
        EggSupplyController.premiumRecheckDelay - const Duration(seconds: 1),
      );
      expect(supply.loadCalls, 2); // まだ読み直さない
      await tester.pump(const Duration(seconds: 2));
      expect(supply.loadCalls, 3);
      expect(valueOf(container).premium.active, isTrue);
      expect(valueOf(container).premium.pending, 1);

      // もう一度だけ。そのあとは読み直し続けない。
      await tester.pump(const Duration(minutes: 1));
      expect(supply.loadCalls, 3);

      container.dispose();
    });

    testWidgets('待っているあいだに画面を離れても、あとから読み直しが走らない', (tester) async {
      final supply = _FakeSupply(supplyStatus());
      final container = containerWith(supply);

      await container.read(eggSupplyControllerProvider.future);
      container.read(premiumFlag.notifier).state = true;
      await tester.pump(const Duration(milliseconds: 1));
      expect(supply.loadCalls, 2);

      container.dispose();
      await tester.pump(const Duration(minutes: 1));
      expect(supply.loadCalls, 2);
    });
  });

  group('受け取りの返事が届かなかったとき', () {
    test('読み直してから失敗を伝える（サーバーで確定していた分を表示に入れる）', () async {
      final supply = _FakeSupply(supplyStatus(stamps: 3, claimable: true));
      final eggs = _FakeEggs();
      final container = containerWith(supply, eggs: eggs);
      addTearDown(container.dispose);

      await container.read(eggSupplyControllerProvider.future);
      await container.read(eggsControllerProvider.future);
      final eggLoads = eggs.loadCalls;

      // サーバーではたまごに替わったが、返事を受け取る前に通信が切れた。
      supply
        ..failure = const NetworkFailure('接続してからもう一度お試しください')
        ..status = supplyStatus(stamps: 0);

      await expectLater(
        container.read(eggSupplyControllerProvider.notifier).claimStampEgg(),
        throwsA(isA<NetworkFailure>()),
      );

      // 古い「受け取る」を残さない。増えたかもしれない卵の一覧も読み直す。
      expect(valueOf(container).stamps.count, 0);
      expect(valueOf(container).stamps.claimable, isFalse);
      expect(eggs.loadCalls, greaterThan(eggLoads));
    });

    test('ジェムの交換でも同じ（古いジェムの数を残さない）', () async {
      final supply = _FakeSupply(supplyStatus(gems: 160));
      final container = containerWith(supply);
      addTearDown(container.dispose);

      await container.read(eggSupplyControllerProvider.future);
      supply
        ..failure = const NetworkFailure('接続してからもう一度お試しください')
        ..status = supplyStatus(gems: 40);

      await expectLater(
        container.read(eggSupplyControllerProvider.notifier).buyPremiumEgg(),
        throwsA(isA<NetworkFailure>()),
      );

      expect(valueOf(container).gems.balance, 40);
    });

    test('読み直しにも失敗したら、いまの表示を残す（エラー画面にしない）', () async {
      final supply = _FakeSupply(supplyStatus(stamps: 3, claimable: true));
      final container = containerWith(supply);
      addTearDown(container.dispose);

      await container.read(eggSupplyControllerProvider.future);
      supply
        ..failure = const NetworkFailure('接続してからもう一度お試しください')
        ..failLoad = true;

      await expectLater(
        container.read(eggSupplyControllerProvider.notifier).claimStampEgg(),
        throwsA(isA<NetworkFailure>()),
      );

      final state = container.read(eggSupplyControllerProvider);
      expect(state.hasError, isFalse);
      expect(state.requireValue.stamps.count, 3);
      expect(state.requireValue.stamps.claimable, isTrue);
    });
  });

  group('ジェム交換の番号', () {
    final uuid = RegExp(
      r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
    );

    test('返事が届かなかった交換をやり直すときは、同じ番号を送る', () async {
      final supply = _FakeSupply(supplyStatus(gems: 300));
      final container = containerWith(supply);
      addTearDown(container.dispose);
      await container.read(eggSupplyControllerProvider.future);
      final notifier = container.read(eggSupplyControllerProvider.notifier);

      // 1回目: 返事が届かなかった（サーバーでは済んでいるかもしれない）。
      supply.failure = const NetworkFailure('接続してからもう一度お試しください');
      await expectLater(
        notifier.buyPremiumEgg(),
        throwsA(isA<NetworkFailure>()),
      );
      // 2回目（やり直し）: 同じ番号で頼む。
      supply.failure = null;
      await notifier.buyPremiumEgg();

      expect(supply.gemRequestIds, hasLength(2));
      expect(supply.gemRequestIds[0], matches(uuid));
      expect(supply.gemRequestIds[1], supply.gemRequestIds[0]);

      // 返事が届いたあとの、次の交換は新しい番号。
      await notifier.buyPremiumEgg();
      expect(supply.gemRequestIds[2], isNot(supply.gemRequestIds[1]));
    });

    test('やり直しまでに時間があくと（10分を超えると）、新しい番号で頼む', () async {
      final supply = _FakeSupply(supplyStatus(gems: 300));
      var now = DateTime(2026, 12, 7, 9);
      final container = containerWith(supply, clock: () => now);
      addTearDown(container.dispose);
      await container.read(eggSupplyControllerProvider.future);
      final notifier = container.read(eggSupplyControllerProvider.notifier);

      // 返事が届かなかった。
      supply.failure = const NetworkFailure('接続してからもう一度お試しください');
      await expectLater(
        notifier.buyPremiumEgg(),
        throwsA(isA<NetworkFailure>()),
      );
      // 9分後のやり直しも届かなかった: まだ同じ番号。
      now = now.add(const Duration(minutes: 9));
      await expectLater(
        notifier.buyPremiumEgg(),
        throwsA(isA<NetworkFailure>()),
      );
      expect(supply.gemRequestIds[1], supply.gemRequestIds[0]);

      // 最初から 10 分を超えたあと（何日もあとでも同じ）: 新しい交換として頼む。
      // 古い番号のままだと「前の交換は済んでいました」で空振りする。
      now = now.add(const Duration(minutes: 2));
      supply.failure = null;
      await notifier.buyPremiumEgg();
      expect(supply.gemRequestIds, hasLength(3));
      expect(supply.gemRequestIds[2], isNot(supply.gemRequestIds[0]));
    });

    test('交換できなかった返事（ジェム不足など）が届いたあとも、次は新しい番号', () async {
      final supply = _FakeSupply(supplyStatus(gems: 40))
        ..gemResult = const GemEggPurchase(
          granted: false,
          reason: EggClaimReason.insufficientGems,
          eggId: null,
          gemBalance: 40,
          cost: EggSupply.gemEggCost,
        );
      final container = containerWith(supply);
      addTearDown(container.dispose);
      await container.read(eggSupplyControllerProvider.future);
      final notifier = container.read(eggSupplyControllerProvider.notifier);

      await notifier.buyPremiumEgg();
      await notifier.buyPremiumEgg();

      expect(supply.gemRequestIds, hasLength(2));
      expect(supply.gemRequestIds[1], isNot(supply.gemRequestIds[0]));
    });
  });

  group('読み直しが重なったとき', () {
    test('遅れて届いた古い返事で、新しい状態を上書きしない', () async {
      final supply = _FakeSupply(supplyStatus(stamps: 1));
      final container = containerWith(supply);
      addTearDown(container.dispose);

      await container.read(eggSupplyControllerProvider.future);
      final notifier = container.read(eggSupplyControllerProvider.notifier);

      supply.holdLoads = true;
      final older = notifier.refresh();
      final newer = notifier.refresh();
      expect(supply.held, hasLength(2));

      // あとから始めた読み直しの返事が、先に届く。
      supply.held[1].complete(supplyStatus(stamps: 3, claimable: true));
      await newer;
      expect(valueOf(container).stamps.count, 3);

      // 先に始めた読み直しの返事が、遅れて届く。
      supply.held[0].complete(supplyStatus(stamps: 1));
      await older;
      expect(valueOf(container).stamps.count, 3);
      expect(valueOf(container).stamps.claimable, isTrue);
    });
  });
}

/// テスト用の「入手の状態」。既定は未加入・スタンプ 2/3・ジェム 40。
EggSupplyStatus supplyStatus({
  int stamps = 2,
  bool claimable = false,
  bool premiumActive = false,
  int pending = 0,
  int gems = 40,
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
        nextAt: null,
        firstEggPoints: EggSupply.premiumFirstEggPoints,
        firstPending: false,
      ),
      gems: GemEggStatus(balance: gems, eggCost: EggSupply.gemEggCost),
      welcomeGranted: 0,
      storageCount: 0,
      storageLimit: 20,
    );

/// たまごの入手のフェイク。[status] をそのまま返す。
class _FakeSupply implements EggSupplyRepository {
  _FakeSupply(this.status);

  EggSupplyStatus status;

  /// true のあいだ、状態の読み込みは失敗する。
  bool failLoad = false;

  /// 入っていれば、受け取り・交換はこの失敗を投げる（返事が届かなかったことを模す）。
  Failure? failure;

  /// true のあいだ、読み込みは [held] の合図を待ってから返す（返事の順番を入れ替える）。
  bool holdLoads = false;
  final List<Completer<EggSupplyStatus>> held = [];

  int loadCalls = 0;

  /// ジェム交換で受け取った番号（呼ばれた順）。
  final List<String> gemRequestIds = [];

  /// 入っていれば、ジェム交換はこの返事を返す（交換できなかった返事を模す）。
  GemEggPurchase? gemResult;

  @override
  Future<EggSupplyStatus> loadStatus() async {
    loadCalls++;
    if (holdLoads) {
      final waiting = Completer<EggSupplyStatus>();
      held.add(waiting);
      return waiting.future;
    }
    if (failLoad) throw const NetworkFailure('接続してからもう一度お試しください');
    return status;
  }

  void _failIfSet() {
    final failed = failure;
    if (failed != null) throw failed;
  }

  @override
  Future<StampEggClaim> claimStampEgg() async {
    _failIfSet();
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
    _failIfSet();
    return PremiumEggClaim(
      granted: status.premium.pending,
      eggIds: const ['egg-premium'],
      firstEgg: false,
      reason: EggClaimReason.granted,
      pending: 0,
      nextAt: null,
    );
  }

  @override
  Future<GemEggPurchase> buyPremiumEgg({required String requestId}) async {
    gemRequestIds.add(requestId);
    _failIfSet();
    final fixed = gemResult;
    if (fixed != null) return fixed;
    return GemEggPurchase(
      granted: true,
      reason: EggClaimReason.granted,
      eggId: 'egg-gem',
      gemBalance: status.gems.balance,
      cost: status.gems.eggCost,
    );
  }
}

/// 卵の一覧のフェイク（育成枠にメインの卵が1つ）。読み込みの回数だけ数える。
class _FakeEggs implements EggRepository {
  int loadCalls = 0;

  @override
  Future<EggsState> loadEggs(EconomyParams params) async {
    loadCalls++;
    return EggsState(
      incubatorSlots: const [
        Egg(
          id: 'main',
          rarity: EggRarity.normal,
          growthPoints: 150,
          location: EggLocation.incubating,
          slotIndex: 1,
          isActive: true,
          acquiredSource: 'starter',
        ),
        null,
        null,
      ],
      storage: const [],
      pooledPoints: 0,
      isOffline: false,
      params: params,
    );
  }

  @override
  Future<EnsureFirstEggResult> ensureFirstEgg() async =>
      EnsureFirstEggResult.notGranted;

  @override
  Future<void> setActiveEgg(String eggId) => throw UnimplementedError();

  @override
  Future<void> moveToStorage(String eggId) => throw UnimplementedError();

  @override
  Future<void> moveToIncubator({
    required String eggId,
    required int slotIndex,
  }) =>
      throw UnimplementedError();

  @override
  Future<HatchResult> hatch(String eggId) => throw UnimplementedError();
}
