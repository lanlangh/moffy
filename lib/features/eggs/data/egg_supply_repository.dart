import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/config/env.dart';
import '../../../core/constants/egg_supply.dart';
import '../../../core/constants/pricing.dart';
import '../../../core/error/failure.dart';
import '../../../core/observability/log.dart';
import '../../../core/providers/supabase_provider.dart';
import '../../../core/sync/connectivity_provider.dart';
import '../domain/egg_models.dart';
import '../domain/egg_supply_models.dart';
import 'egg_repository.dart';

/// たまごの入手（スタンプ・プレミアムたまご便・ジェム交換）のデータ層。
///
/// 信頼境界（ARCHITECTURE §2-3 / migration 0020）:
///   * 数えるのも、たまごを渡すのも、ジェムを減らすのもサーバーの RPC。
///     クライアントは「受け取りたい」「交換したい」と頼み、返事を表示するだけ。
///   * 受け取れなかった理由は例外ではなく返事の `reason` で届く（`storage_full` など）。
///     例外になるのは通信の失敗とサーバーのエラーだけ。
abstract interface class EggSupplyRepository {
  /// いまの状態（スタンプ・たまご便・ジェム・保管庫の空き）。
  ///
  /// サーバーはこの呼び出しのついでに「はじめの補充」を届けることがある
  /// （[EggSupplyStatus.welcomeGranted] が 1 以上なら、卵の一覧を読み直す）。
  Future<EggSupplyStatus> loadStatus();

  /// そろっているスタンプをたまご1個に替える（置き場所が無くて止まっていた分）。
  Future<StampEggClaim> claimStampEgg();

  /// たまっているプレミアムたまご便を受け取る（置ける分だけ）。
  Future<PremiumEggClaim> claimPremiumEggs();

  /// ジェムをプレミアムたまご1個に交換する。
  ///
  /// [requestId] は「交換する」1回ぶんの番号（`newRequestId()`）。返事が届かなかった交換を
  /// やり直すときは同じ番号を渡す。サーバーは同じ番号を1回ぶんとして扱い、もう一度は引かない
  /// （そのときの返事は [GemEggPurchase.replayed] が true）。
  Future<GemEggPurchase> buyPremiumEgg({required String requestId});
}

/// Supabase 本実装。返事は jsonb。引数があるのはジェム交換（1回ぶんの番号）だけ。
class SupabaseEggSupplyRepository implements EggSupplyRepository {
  SupabaseEggSupplyRepository(this._ref, this._client);

  final Ref _ref;
  final SupabaseClient _client;

  /// RPC を1つ呼び、返事を Map にして返す。
  Future<Map<String, Object?>> _call(
    String fn, {
    Map<String, Object?>? params,
  }) async {
    if (!_ref.read(isOnlineProvider)) {
      throw const NetworkFailure('接続してからもう一度お試しください');
    }
    try {
      final res = await _client.rpc(fn, params: params);
      if (res is! Map) {
        throw const ServerFailure('サーバーの返事を読み取れませんでした');
      }
      return res.cast<String, Object?>();
    } on PostgrestException catch (e, st) {
      Log.e('$fn failed: ${e.code}', error: e, stack: st);
      throw ServerFailure('サーバーでエラーが発生しました', e);
    }
  }

  @override
  Future<EggSupplyStatus> loadStatus() async =>
      EggSupplyStatus.fromJson(await _call('fn_egg_supply_status'));

  @override
  Future<StampEggClaim> claimStampEgg() async =>
      StampEggClaim.fromJson(await _call('fn_claim_stamp_egg'));

  @override
  Future<PremiumEggClaim> claimPremiumEggs() async =>
      PremiumEggClaim.fromJson(await _call('fn_claim_premium_eggs'));

  @override
  Future<GemEggPurchase> buyPremiumEgg({required String requestId}) async =>
      GemEggPurchase.fromJson(
        await _call(
          'fn_buy_premium_egg',
          params: {'p_request_id': requestId},
        ),
      );
}

/// モック実装（FORCE_MOCK・Web プレビュー・テスト）。
///
/// 見本の状態: スタンプ 2/3、たまご便は加入中で1個受け取り待ち、ジェムは交換1回ぶん。
///
/// ⚠️ 見本は「加入中の人の見え方」を出す（プレビューでたまご便の受け取りを見られるように
/// するため）。プレビューの利用者そのものは未加入（`isPremiumProvider` は false）なので、
/// 本番の未加入の人の見え方とは違う: 本番ではサーバーが `not_premium` を返し、シートには
/// 「プレミアムなら◯日に1個届きます」の行が出て、たまごタブの「届いています」は出ない
/// （その出し分けは test/egg_supply_widgets_test.dart で確かめている）。
/// 保管庫の上限も見本では無料の値のまま。「はじめての1個」は再現していない。
/// 受け取り・交換は画面の上で動く（卵は [MockEggRepository] の見本に足す）。
/// 本番と同じく、置き場所（空いている育成枠 → 保管庫）が無ければ `storage_full` を返す。
class MockEggSupplyRepository implements EggSupplyRepository {
  MockEggSupplyRepository(this._ref);

  final Ref _ref;

  int _stamps = 2;
  int _premiumPending = 1;
  int _gems = EggSupply.gemEggCost + 40;
  int _serial = 0;

  /// 済んだジェム交換（番号 → 届いた卵の id）。本番と同じく、同じ番号は1回ぶん。
  final Map<String, String> _gemPurchases = {};

  /// 次の1個がたまる時刻（見本: 約2日後）。
  final DateTime _nextAt = DateTime.now().add(const Duration(hours: 40));

  void _requireOnline() {
    if (!_ref.read(isOnlineProvider)) {
      throw const NetworkFailure('接続してからもう一度お試しください');
    }
  }

  Egg? _place(EggRarity rarity, String source) {
    _serial++;
    return MockEggRepository.placeMockEgg(
      id: 'egg_mock_supply_$_serial',
      rarity: rarity,
      acquiredSource: source,
    );
  }

  @override
  Future<EggSupplyStatus> loadStatus() async {
    _requireOnline();
    final full = _premiumPending >= EggSupply.premiumEggMaxPending;
    return EggSupplyStatus(
      stamps: StampStatus(
        count: _stamps,
        needed: EggSupply.stampsRequired,
        claimable: _stamps >= EggSupply.stampsRequired,
      ),
      premium: PremiumEggStatus(
        active: true,
        pending: _premiumPending,
        maxPending: EggSupply.premiumEggMaxPending,
        intervalHours: EggSupply.premiumEggIntervalHours,
        nextAt: full ? null : _nextAt,
        firstEggPoints: EggSupply.premiumFirstEggPoints,
        firstPending: false,
      ),
      gems: GemEggStatus(balance: _gems, eggCost: EggSupply.gemEggCost),
      welcomeGranted: 0,
      storageCount: MockEggRepository.mockStorageCount,
      storageLimit: StorageLimits.freeStorageSlots,
    );
  }

  @override
  Future<StampEggClaim> claimStampEgg() async {
    _requireOnline();
    if (_stamps < EggSupply.stampsRequired) {
      return StampEggClaim(
        granted: false,
        reason: EggClaimReason.notEnoughStamps,
        eggId: null,
        stamps: _stamps,
        needed: EggSupply.stampsRequired,
      );
    }
    final egg = _place(EggRarity.normal, EggSources.stamp);
    if (egg == null) {
      return StampEggClaim(
        granted: false,
        reason: EggClaimReason.storageFull,
        eggId: null,
        stamps: _stamps,
        needed: EggSupply.stampsRequired,
      );
    }
    _stamps = 0;
    return StampEggClaim(
      granted: true,
      reason: EggClaimReason.granted,
      eggId: egg.id,
      stamps: _stamps,
      needed: EggSupply.stampsRequired,
    );
  }

  @override
  Future<PremiumEggClaim> claimPremiumEggs() async {
    _requireOnline();
    if (_premiumPending <= 0) {
      return PremiumEggClaim(
        granted: 0,
        eggIds: const [],
        firstEgg: false,
        reason: EggClaimReason.nothingPending,
        pending: 0,
        nextAt: _nextAt,
      );
    }
    final ids = <String>[];
    while (_premiumPending > 0) {
      final egg = _place(EggRarity.epic, EggSources.premium);
      if (egg == null) break;
      ids.add(egg.id);
      _premiumPending--;
    }
    return PremiumEggClaim(
      granted: ids.length,
      eggIds: ids,
      firstEgg: false,
      reason:
          ids.isEmpty ? EggClaimReason.storageFull : EggClaimReason.granted,
      pending: _premiumPending,
      nextAt: _nextAt,
    );
  }

  @override
  Future<GemEggPurchase> buyPremiumEgg({required String requestId}) async {
    _requireOnline();
    final done = _gemPurchases[requestId];
    if (done != null) {
      return GemEggPurchase(
        granted: true,
        reason: EggClaimReason.granted,
        eggId: done,
        gemBalance: _gems,
        cost: EggSupply.gemEggCost,
        replayed: true,
      );
    }
    if (_gems < EggSupply.gemEggCost) {
      return GemEggPurchase(
        granted: false,
        reason: EggClaimReason.insufficientGems,
        eggId: null,
        gemBalance: _gems,
        cost: EggSupply.gemEggCost,
      );
    }
    final egg = _place(EggRarity.rare, EggSources.premium);
    if (egg == null) {
      return GemEggPurchase(
        granted: false,
        reason: EggClaimReason.storageFull,
        eggId: null,
        gemBalance: _gems,
        cost: EggSupply.gemEggCost,
      );
    }
    _gems -= EggSupply.gemEggCost;
    _gemPurchases[requestId] = egg.id;
    return GemEggPurchase(
      granted: true,
      reason: EggClaimReason.granted,
      eggId: egg.id,
      gemBalance: _gems,
      cost: EggSupply.gemEggCost,
    );
  }
}

/// たまごの入手のリポジトリの DI。テストでは override できる。
/// 実バックエンドを使う設定（Env.useSupabase）なら本実装、それ以外はモック
/// （プレビューの受け取りが本番の RPC を叩かないようにする）。
final eggSupplyRepositoryProvider = Provider<EggSupplyRepository>((ref) {
  if (Env.useSupabase) {
    return SupabaseEggSupplyRepository(ref, ref.read(supabaseClientProvider));
  }
  return MockEggSupplyRepository(ref);
});
