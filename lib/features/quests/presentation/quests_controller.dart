import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/egg_supply.dart';
import '../../../core/constants/remote_config.dart';
import '../../../core/error/failure.dart';
import '../../../core/observability/analytics_events.dart';
import '../../../core/observability/observability_providers.dart';
import '../../../core/sync/connectivity_provider.dart';
import '../../../core/sync/day_finalized_tick.dart';
import '../../eggs/presentation/egg_supply_controller.dart';
import '../../eggs/presentation/eggs_controller.dart';
import '../data/quest_repository.dart';
import '../domain/quest_models.dart';

/// クエスト画面の状態管理（ARCHITECTURE §1-3 / AsyncNotifier）。
///
/// AsyncValue<QuestsState> で loading/error を型で担保。受取（claim）はリポジトリへ委譲し、
/// 完了後に再読込する。受取の確定はサーバーRPCの責務であり、ここは「口」を呼ぶだけ。
class QuestsController extends AsyncNotifier<QuestsState> {
  @override
  Future<QuestsState> build() => _load();

  Future<QuestsState> _load() async {
    final params = await ref.watch(economyParamsProvider.future);

    // 前日分のサーバー確定で進捗が変わる（reduce_total / points_earn / streak_keep は
    // usage_daily の is_finalized・point_ledger・streaks から再算出されるため）。
    // watch していないとキャッシュを返し続け、「ptは入ったのにクエストが未達のまま」に
    // なる（Codex 第2次レビュー #6）。
    ref.watch(dayFinalizedTickProvider);

    final repo = ref.read(questRepositoryProvider);
    return repo.loadQuests(params);
  }

  Future<void> refresh() async {
    state = const AsyncValue.loading();
    state = await AsyncValue.guard(_load);
  }

  /// 達成済みクエストの報酬を受け取る（オンライン必須 / S8）。
  ///
  /// オフライン時は [NetworkFailure] を返し、画面側で理由表示する（二重消費防止）。
  /// 成功時は null（=エラーなし）を返し、状態を再読込する。失敗時は [Failure] を返し
  /// 画面でスナックバー表示する（二重付与せずリトライ可能 / §5-3）。
  Future<Failure?> claim(String questId) async {
    final isOnline = ref.read(isOnlineProvider);
    if (!isOnline) {
      return const NetworkFailure('受け取りには接続が必要です');
    }
    try {
      final claimed =
          await ref.read(questRepositoryProvider).claimReward(questId);
      // 観測: クエスト報酬の受取（リテンション補助 / PRD §5-5）。受取成功直後に発火する。
      // PII/生データ（pt・ジェム数値）は載せない（区分のみで足りるため props なし）。
      final analytics = ref.read(analyticsProvider);
      analytics.capture(AnalyticsEvents.questClaimed);
      if (claimed.reward.eggRarity != null) {
        // 報酬にたまごが入っていた（入手元と個数だけを送る）。
        analytics.capture(
          AnalyticsEvents.eggAcquired,
          properties: {
            AnalyticsProps.eggSource: EggSources.quest,
            AnalyticsProps.count: 1,
          },
        );
      }
      await refresh();
      await _reloadRewardTargets();
      return null;
    } on Failure catch (f) {
      // 期限切れは一覧が古いということ。読み直して、受け取れない行を残さない。
      if (f.message == kQuestExpiredMessage) await refresh();
      return f;
    } catch (_) {
      return const UnknownFailure('受け取りに失敗しました。もう一度お試しください。');
    }
  }

  /// 報酬で変わるほかの画面の状態（たまごの一覧・ジェムの数）を読み直す。
  ///
  /// 報酬のたまごはサーバーが置く。読み直さないと、たまごタブを開いても新しいたまごが
  /// 出てこない。どちらの読み直しも失敗は自分の状態に入れるので、ここでは待つだけ。
  Future<void> _reloadRewardTargets() async {
    await Future.wait([
      ref.read(eggsControllerProvider.notifier).refresh(),
      ref.read(eggSupplyControllerProvider.notifier).refresh(),
    ]);
  }
}

final questsControllerProvider =
    AsyncNotifierProvider<QuestsController, QuestsState>(QuestsController.new);
