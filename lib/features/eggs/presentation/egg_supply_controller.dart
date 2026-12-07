import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/observability/analytics_events.dart';
import '../../../core/observability/observability_providers.dart';
import '../../../core/sync/day_finalized_tick.dart';
import '../../../core/sync/egg_arrival_notice.dart';
import '../data/egg_supply_repository.dart';
import '../domain/egg_supply_models.dart';
import 'eggs_controller.dart';

/// 「たまごを手に入れる」シートを開いた場所（計測の `source` の値）。
abstract final class EggSupplyEntry {
  /// 育成枠の空き枠をタップ。
  static const String slot = 'slot';

  /// たまごタブの常設の入口。
  static const String button = 'button';

  /// 卵が1つも無いときの案内。
  static const String emptyState = 'empty_state';
}

/// 「たまごを手に入れる」シートの行（計測の `row` の値）。
abstract final class EggSupplyRow {
  static const String storage = 'storage';
  static const String stamp = 'stamp';
  static const String premiumClaim = 'premium_claim';
  static const String premiumUpsell = 'premium_upsell';
  static const String gem = 'gem';
  static const String odds = 'odds';
}

/// プレミアムたまご便を受け取った場所（計測の `source` の値）。
abstract final class PremiumEggClaimSource {
  static const String eggSheet = 'egg_sheet';
  static const String eggsTab = 'eggs_tab';
}

/// たまごの入手（スタンプ・プレミアムたまご便・ジェム交換）の状態管理。
///
/// 受け取り・交換はサーバーの RPC が確定する。ここは頼んで、返事のあとに
/// 「入手の状態」と「卵の一覧」を読み直すだけ（クライアントは何も加算しない）。
class EggSupplyController extends AsyncNotifier<EggSupplyStatus> {
  @override
  Future<EggSupplyStatus> build() {
    // 前日分が確定するとスタンプが増える（fn_finalize_day）。確定の合図で読み直す。
    ref.watch(dayFinalizedTickProvider);
    return _load();
  }

  Future<EggSupplyStatus> _load() async {
    final status = await ref.read(eggSupplyRepositoryProvider).loadStatus();
    final welcome = status.welcomeGranted;
    if (welcome > 0) {
      // サーバーがこの呼び出しのついでに「はじめの補充」を届けた。
      // 卵の一覧を読み直し、たまごタブに知らせる（[eggArrivalNoticeProvider]）。
      ref.read(analyticsProvider).capture(
        AnalyticsEvents.eggAcquired,
        properties: {
          AnalyticsProps.eggSource: EggSources.welcome,
          AnalyticsProps.count: welcome,
        },
      );
      ref.read(eggArrivalNoticeProvider.notifier).state += welcome;
      await _reloadEggs();
    }
    return status;
  }

  /// 卵の一覧を読み直す（失敗しても入手の状態は返す。一覧は次の読み込みで直る）。
  Future<void> _reloadEggs() async {
    try {
      await ref.read(eggsControllerProvider.notifier).refresh();
    } catch (_) {
      // refresh は失敗を state に入れるので、ここへ来るのは破棄後の呼び出しなど。
    }
  }

  /// 読み直す。表示中の値があればそれを出したまま、新しい返事で差し替える。
  Future<void> refresh() async {
    if (!state.hasValue) state = const AsyncValue.loading();
    state = await AsyncValue.guard(_load);
  }

  /// そろっているスタンプをたまご1個に替える。
  Future<StampEggClaim> claimStampEgg() async {
    final result = await ref.read(eggSupplyRepositoryProvider).claimStampEgg();
    if (result.granted) {
      final analytics = ref.read(analyticsProvider);
      analytics.capture(AnalyticsEvents.stampEggClaimed);
      analytics.capture(
        AnalyticsEvents.eggAcquired,
        properties: {
          AnalyticsProps.eggSource: EggSources.stamp,
          AnalyticsProps.count: 1,
        },
      );
    }
    await _afterChange(eggsChanged: result.granted);
    return result;
  }

  /// たまっているプレミアムたまご便を受け取る。
  /// [source] はどこから受け取ったか（[PremiumEggClaimSource] / 計測用）。
  Future<PremiumEggClaim> claimPremiumEggs({required String source}) async {
    final result =
        await ref.read(eggSupplyRepositoryProvider).claimPremiumEggs();
    if (result.anyGranted) {
      final analytics = ref.read(analyticsProvider);
      analytics.capture(
        AnalyticsEvents.premiumEggsClaimed,
        properties: {
          AnalyticsProps.count: result.granted,
          AnalyticsProps.source: source,
        },
      );
      analytics.capture(
        AnalyticsEvents.eggAcquired,
        properties: {
          AnalyticsProps.eggSource: EggSources.premium,
          AnalyticsProps.count: result.granted,
        },
      );
    }
    await _afterChange(eggsChanged: result.anyGranted);
    return result;
  }

  /// ジェムをプレミアムたまご1個に交換する。
  Future<GemEggPurchase> buyPremiumEgg() async {
    final result = await ref.read(eggSupplyRepositoryProvider).buyPremiumEgg();
    if (result.granted) {
      final analytics = ref.read(analyticsProvider);
      analytics.capture(AnalyticsEvents.gemEggExchanged);
      analytics.capture(
        AnalyticsEvents.eggAcquired,
        properties: {
          AnalyticsProps.eggSource: EggSources.gem,
          AnalyticsProps.count: 1,
        },
      );
    }
    await _afterChange(eggsChanged: result.granted);
    return result;
  }

  /// 受け取り・交換のあと、入手の状態（と、卵が増えたなら卵の一覧）を読み直す。
  Future<void> _afterChange({required bool eggsChanged}) async {
    await refresh();
    if (eggsChanged) await _reloadEggs();
  }
}

final eggSupplyControllerProvider =
    AsyncNotifierProvider<EggSupplyController, EggSupplyStatus>(
  EggSupplyController.new,
);
