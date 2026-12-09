import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/iap/iap_providers.dart';
import '../../../core/observability/analytics_events.dart';
import '../../../core/observability/observability_providers.dart';
import '../../../core/sync/day_finalized_tick.dart';
import '../../../core/sync/egg_arrival_notice.dart';
import '../../../core/sync/request_id.dart';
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
  /// 購入の直後、サーバーがまだ加入を知らなかったときに、もう一度読み直すまでの間。
  static const Duration premiumRecheckDelay = Duration(seconds: 8);

  /// 読み直しの通し番号。いちばん新しく始めた読み直しの返事だけを状態に入れる
  /// （遅れて届いた古い返事で、受け取ったあとの状態を上書きしない）。
  int _refreshSeq = 0;

  /// 購入の直後の、もう一度の読み直し。
  Timer? _premiumRecheck;

  /// 返事が届かなかったジェム交換を、同じ番号でやり直す時間。
  ///
  /// これを過ぎたら新しい交換として頼む。番号をいつまでも持っていると、何日もあとの交換が
  /// 「前の交換は済んでいました」で空振りする（ジェムが足りなくなってボタンを押せないまま
  /// 番号だけが残る場合がある）。
  static const Duration gemRequestRetryWindow = Duration(minutes: 10);

  /// 返事をまだ受け取っていないジェム交換の番号と、それを作った時刻。
  ///
  /// 返事が届かなかった交換は、サーバーでは済んでいるかもしれない。やり直すときに同じ番号を
  /// 送れば、サーバーは同じ1回として扱う（二重に引かない）。返事が届いたら空にする。
  /// 番号はアプリが動いているあいだだけ持つ（アプリを終了したあとのやり直しは新しい番号に
  /// なる。そのときは、起動時の読み直しで減ったジェムが見えている）。
  String? _pendingGemRequestId;
  DateTime? _pendingGemRequestAt;

  /// ジェム交換1回ぶんの番号。やり直しなら前の番号、そうでなければ新しく作る。
  String _gemRequestId() {
    final now = ref.read(eggSupplyClockProvider)();
    final id = _pendingGemRequestId;
    final at = _pendingGemRequestAt;
    if (id != null &&
        at != null &&
        !now.isBefore(at) &&
        now.difference(at) <= gemRequestRetryWindow) {
      return id;
    }
    final fresh = newRequestId();
    _pendingGemRequestId = fresh;
    _pendingGemRequestAt = now;
    return fresh;
  }

  @override
  Future<EggSupplyStatus> build() {
    // 前日分が確定するとスタンプが増える（fn_finalize_day）。確定の合図で読み直す。
    ref.watch(dayFinalizedTickProvider);
    // 課金の状態が変わったら読み直す。読み直さないと、購入してたまごタブに戻っても
    // 前に読んだ「未加入」のままで、たまご便の案内が出ない。
    ref.listen<bool>(isPremiumProvider, (previous, next) {
      if (previous == next) return;
      unawaited(_onPremiumChanged(next));
    });
    ref.onDispose(() => _premiumRecheck?.cancel());
    // ここから読み込みを始める。これより前に始めた読み直しの返事は使わない。
    _refreshSeq++;
    return _load();
  }

  Future<void> _onPremiumChanged(bool isPremium) async {
    _premiumRecheck?.cancel();
    _premiumRecheck = null;
    await refresh();
    // サーバーが加入を知るのは、ストアからの通知（Webhook）が届いてから。数秒おくれることが
    // ある。まだ「未加入」の返事なら、少しおいてもう一度だけ読み直す（それでも未加入なら、
    // シートの「もう一度確かめる」から読み直せる）。
    if (isPremium && state.valueOrNull?.premium.active == false) {
      _premiumRecheck = Timer(premiumRecheckDelay, () => unawaited(refresh()));
    }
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
    final seq = ++_refreshSeq;
    if (!state.hasValue) state = const AsyncValue.loading();
    final next = await AsyncValue.guard(_load);
    // あとから始めた読み直しがあれば、そちらの返事に任せる。
    if (seq != _refreshSeq) return;
    state = next;
  }

  /// サーバーへの頼みごと（受け取り・交換）を1つ実行する。
  ///
  /// 返事を受け取れずに終わったとき（途中で通信が切れた等）は、サーバーでは確定している
  /// かもしれない。読み直してから失敗を伝える（古い「受け取る」やジェムの数を残さない）。
  Future<T> _request<T>(Future<T> Function() call) async {
    try {
      return await call();
    } catch (_) {
      await _refreshAfterFailure();
      rethrow;
    }
  }

  /// 失敗のあとの読み直し。読めたときだけ差し替える（通信が切れたままなら、いまの表示を
  /// 残す。行ごと消して「読み込めませんでした」にしない）。
  Future<void> _refreshAfterFailure() async {
    final seq = ++_refreshSeq;
    final next = await AsyncValue.guard(_load);
    if (seq != _refreshSeq || next.hasError) return;
    state = next;
    await _reloadEggs();
  }

  /// そろっているスタンプをたまご1個に替える。
  Future<StampEggClaim> claimStampEgg() async {
    final result = await _request(
      () => ref.read(eggSupplyRepositoryProvider).claimStampEgg(),
    );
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
    final result = await _request(
      () => ref.read(eggSupplyRepositoryProvider).claimPremiumEggs(),
    );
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
    final requestId = _gemRequestId();
    final result = await _request(
      () => ref
          .read(eggSupplyRepositoryProvider)
          .buyPremiumEgg(requestId: requestId),
    );
    // 返事が届いた（交換できた／できなかった）。次の交換は新しい番号で頼む。
    // （この呼び出しの番号のときだけ空にする。あとから作られた別の番号は消さない。）
    if (_pendingGemRequestId == requestId) {
      _pendingGemRequestId = null;
      _pendingGemRequestAt = null;
    }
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

/// いまの時刻を返す関数（テストから差し替える）。
final eggSupplyClockProvider =
    Provider<DateTime Function()>((ref) => DateTime.now);

final eggSupplyControllerProvider =
    AsyncNotifierProvider<EggSupplyController, EggSupplyStatus>(
  EggSupplyController.new,
);
