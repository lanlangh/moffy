/// たまごの入手（スタンプ・プレミアムたまご便・ジェム交換）のドメインモデル。
///
/// 信頼境界（ARCHITECTURE §2-3 / migration 0020）:
///   * スタンプを数えるのも、たまごを渡すのも、ジェムを減らすのもサーバーの RPC。
///     ここは返事（jsonb）を読むだけで、クライアントは何も加算しない。
///   * 「加入中か」もサーバーの判定（`premium.active`）を正とする。
library;

import '../../../core/constants/egg_supply.dart';

export '../../../core/constants/egg_supply.dart'
    show EggSources, kEggStorageFullMessage;

int _asInt(Object? v, [int fallback = 0]) => v is num ? v.toInt() : fallback;

Map<String, Object?> _asMap(Object? v) =>
    v is Map ? v.cast<String, Object?>() : const <String, Object?>{};

DateTime? _asTime(Object? v) => v is String ? DateTime.tryParse(v) : null;

/// 減らせた日スタンプ（◎か○の日に1個。そろうとたまご1個）。
class StampStatus {
  const StampStatus({
    required this.count,
    required this.needed,
    required this.claimable,
  });

  /// いまたまっている数。
  final int count;

  /// たまご1個に必要な数（`egg_stamp.required`）。
  final int needed;

  /// そろっているのに置き場所が無くて届いていない（［受け取る］を出す）。
  final bool claimable;

  /// たまごまであと何個（＝あと何日）。
  int get remaining {
    final left = needed - count;
    return left < 0 ? 0 : left;
  }

  factory StampStatus.fromJson(Map<String, Object?> j) {
    final needed = _asInt(j['required'], EggSupply.stampsRequired);
    final count = _asInt(j['count']);
    return StampStatus(
      count: count < 0 ? 0 : count,
      needed: needed <= 0 ? EggSupply.stampsRequired : needed,
      claimable: j['claimable'] == true,
    );
  }
}

/// プレミアムたまご便（加入中は一定の間隔で1個たまる）。
class PremiumEggStatus {
  const PremiumEggStatus({
    required this.active,
    required this.pending,
    required this.maxPending,
    required this.intervalHours,
    required this.nextAt,
    required this.firstEggPoints,
    required this.firstPending,
  });

  /// サーバーが加入中と判定しているか。
  final bool active;

  /// いま受け取れる数（はじめての1個を含む）。
  final int pending;

  /// 受け取らずにためておける数。
  final int maxPending;

  /// 1個たまる間隔（時間）。
  final int intervalHours;

  /// 次の1個がたまる時刻。未加入・上限いっぱいのときは null。
  final DateTime? nextAt;

  /// はじめての1個に入っているポイント。
  final int firstEggPoints;

  /// はじめての1個がまだ受け取られていないか。
  final bool firstPending;

  /// 加入中で、いま受け取れるたまごがあるか。
  bool get hasPending => active && pending > 0;

  /// 上限までたまっているか（これ以上はたまらない）。
  bool get isFull => active && pending >= maxPending;

  /// 未加入（サーバーの返事に premium が無いときの既定）。
  static const PremiumEggStatus inactive = PremiumEggStatus(
    active: false,
    pending: 0,
    maxPending: EggSupply.premiumEggMaxPending,
    intervalHours: EggSupply.premiumEggIntervalHours,
    nextAt: null,
    firstEggPoints: EggSupply.premiumFirstEggPoints,
    firstPending: false,
  );

  factory PremiumEggStatus.fromJson(Map<String, Object?> j) {
    final pending = _asInt(j['pending']);
    return PremiumEggStatus(
      active: j['active'] == true,
      pending: pending < 0 ? 0 : pending,
      maxPending: _asInt(j['max_pending'], EggSupply.premiumEggMaxPending),
      intervalHours:
          _asInt(j['interval_hours'], EggSupply.premiumEggIntervalHours),
      nextAt: _asTime(j['next_at']),
      firstEggPoints:
          _asInt(j['first_egg_points'], EggSupply.premiumFirstEggPoints),
      firstPending: j['first_pending'] == true,
    );
  }
}

/// ジェムでの交換（所持と必要数）。
class GemEggStatus {
  const GemEggStatus({required this.balance, required this.eggCost});

  /// いま持っているジェム。
  final int balance;

  /// プレミアムたまご1個に必要なジェム。
  final int eggCost;

  bool get canAfford => balance >= eggCost;

  factory GemEggStatus.fromJson(Map<String, Object?> j) {
    final cost = _asInt(j['egg_cost'], EggSupply.gemEggCost);
    return GemEggStatus(
      balance: _asInt(j['balance']),
      eggCost: cost <= 0 ? EggSupply.gemEggCost : cost,
    );
  }
}

/// `fn_egg_supply_status()` の返事。
class EggSupplyStatus {
  const EggSupplyStatus({
    required this.stamps,
    required this.premium,
    required this.gems,
    required this.welcomeGranted,
    required this.storageCount,
    required this.storageLimit,
  });

  final StampStatus stamps;
  final PremiumEggStatus premium;
  final GemEggStatus gems;

  /// この呼び出しでサーバーが届けた「はじめの補充」のたまごの数（0 なら何も届いていない）。
  final int welcomeGranted;

  /// 保管庫にあるたまごの数。
  final int storageCount;

  /// 保管庫の上限（プランで変わる）。
  final int storageLimit;

  factory EggSupplyStatus.fromJson(Map<String, Object?> j) {
    final storage = _asMap(j['storage']);
    return EggSupplyStatus(
      stamps: StampStatus.fromJson(_asMap(j['stamps'])),
      premium: j['premium'] is Map
          ? PremiumEggStatus.fromJson(_asMap(j['premium']))
          : PremiumEggStatus.inactive,
      gems: GemEggStatus.fromJson(_asMap(j['gems'])),
      welcomeGranted: _asInt(_asMap(j['welcome'])['granted']),
      storageCount: _asInt(storage['count']),
      storageLimit: _asInt(storage['limit']),
    );
  }
}

/// 受け取り・交換の結果の理由（サーバーの `reason`）。
enum EggClaimReason {
  granted,
  notEnoughStamps,
  storageFull,
  notPremium,
  nothingPending,
  insufficientGems,

  /// 交換を受け付けていない（サーバーの設定で止めている）。
  unavailable,

  /// 知らない値（新しいサーバーの返事など）。
  unknown;

  static EggClaimReason fromWire(Object? s) => switch (s) {
        'granted' => EggClaimReason.granted,
        'not_enough_stamps' => EggClaimReason.notEnoughStamps,
        'storage_full' => EggClaimReason.storageFull,
        'not_premium' => EggClaimReason.notPremium,
        'nothing_pending' => EggClaimReason.nothingPending,
        'insufficient_gems' => EggClaimReason.insufficientGems,
        'unavailable' => EggClaimReason.unavailable,
        _ => EggClaimReason.unknown,
      };

  /// 受け取れなかったときに出す案内（責めない文言）。
  String get failureMessage => switch (this) {
        EggClaimReason.storageFull => kEggStorageFullMessage,
        EggClaimReason.notEnoughStamps => 'スタンプがまだそろっていません',
        EggClaimReason.notPremium => 'プレミアムに加入すると届きます',
        EggClaimReason.nothingPending => 'いま受け取れるたまごはありません',
        EggClaimReason.insufficientGems => 'ジェムが足りません',
        EggClaimReason.unavailable => 'いまは交換できません',
        EggClaimReason.granted ||
        EggClaimReason.unknown =>
          '受け取れませんでした。もう一度お試しください。',
      };
}

/// `fn_claim_stamp_egg()` の返事。
class StampEggClaim {
  const StampEggClaim({
    required this.granted,
    required this.reason,
    required this.eggId,
    required this.stamps,
    required this.needed,
  });

  final bool granted;
  final EggClaimReason reason;
  final String? eggId;

  /// 受け取ったあとのスタンプの数。
  final int stamps;
  final int needed;

  factory StampEggClaim.fromJson(Map<String, Object?> j) => StampEggClaim(
        granted: j['granted'] == true,
        reason: EggClaimReason.fromWire(j['reason']),
        eggId: j['egg_id'] as String?,
        stamps: _asInt(j['stamps']),
        needed: _asInt(j['required'], EggSupply.stampsRequired),
      );
}

/// `fn_claim_premium_eggs()` の返事。
class PremiumEggClaim {
  const PremiumEggClaim({
    required this.granted,
    required this.eggIds,
    required this.firstEgg,
    required this.reason,
    required this.pending,
    required this.nextAt,
  });

  /// 今回置けた数（満杯で一部だけのときは [pending] が残る）。
  final int granted;
  final List<String> eggIds;

  /// 今回の中に「はじめての1個」（少し育った状態）が入っているか。
  final bool firstEgg;
  final EggClaimReason reason;

  /// まだ受け取れていない数。
  final int pending;
  final DateTime? nextAt;

  /// 1個でも受け取れたか。
  bool get anyGranted => granted > 0;

  /// 受け取れたが、置き場所が足りず一部が残っているか。
  bool get isPartial => granted > 0 && pending > 0;

  factory PremiumEggClaim.fromJson(Map<String, Object?> j) {
    final rawIds = j['egg_ids'];
    return PremiumEggClaim(
      granted: _asInt(j['granted']),
      eggIds: rawIds is List
          ? rawIds.whereType<String>().toList()
          : const <String>[],
      firstEgg: j['first_egg'] == true,
      reason: EggClaimReason.fromWire(j['reason']),
      pending: _asInt(j['pending']),
      nextAt: _asTime(j['next_at']),
    );
  }
}

/// `fn_buy_premium_egg(p_request_id)` の返事。
class GemEggPurchase {
  const GemEggPurchase({
    required this.granted,
    required this.reason,
    required this.eggId,
    required this.gemBalance,
    required this.cost,
    this.replayed = false,
  });

  final bool granted;
  final EggClaimReason reason;
  final String? eggId;

  /// 交換したあとのジェム。
  final int gemBalance;
  final int cost;

  /// 同じ番号の交換が前に済んでいた（今回は何も引いていない）。
  /// 返事が届かなかった交換をやり直したときに true になる。
  final bool replayed;

  factory GemEggPurchase.fromJson(Map<String, Object?> j) => GemEggPurchase(
        granted: j['granted'] == true,
        reason: EggClaimReason.fromWire(j['reason']),
        eggId: j['egg_id'] as String?,
        gemBalance: _asInt(j['gem_balance']),
        cost: _asInt(j['cost'], EggSupply.gemEggCost),
        replayed: j['replayed'] == true,
      );
}

/// ジェム交換のあとに出すひとこと。
///
/// やり直しで「前の交換が済んでいた」と分かったときは、もう一度引かれていないことを伝える。
String gemEggPurchaseSuccessMessage(GemEggPurchase result) => result.replayed
    ? 'さきほどの交換は完了していました（ジェムは1回ぶんだけ使っています）'
    : 'プレミアムたまごが1個届きました';

/// スタンプの行に出すひとこと（「あと1日で たまご1個」）。
String stampProgressLabel(StampStatus stamps) {
  if (stamps.claimable) return 'たまごを1個受け取れます';
  final left = stamps.remaining;
  if (left <= 0) return 'もうすぐたまごが届きます';
  return 'あと$left日で たまご1個';
}

/// たまごスタンプの説明（クエストタブ）。
///
/// [needed] はたまご1個に必要なスタンプの数（サーバーの返事）。まだ読めていなければ
/// null を渡し、数を書かない言い方にする（アプリ内の数で埋めない）。
String eggStampExplanation(int? needed) {
  final goal = needed == null ? 'そろうと' : '$needed個そろうと';
  return '◎か○の日に、スタンプが1個たまります。$goal、たまごが1個、自動で届きます。';
}

/// 次のたまご便までの残りを言葉にする（「次は 2日後」）。
///
/// 切り上げで数える（「2日と1時間」は「3日後」）。約束より早い日を言わないため。
String premiumEggNextLabel(DateTime nextAt, DateTime now) {
  final minutes = nextAt.difference(now).inMinutes;
  if (minutes <= 0) return 'まもなく届きます';
  final hours = (minutes / 60).ceil();
  if (hours < 24) return '次は 約$hours時間後';
  final days = (hours / 24).ceil();
  return '次は $days日後';
}

/// 「たまごが◯個届きました」（はじめの補充・受け取りの通知）。
String eggsArrivedMessage(int count) => 'たまごが$count個届きました';

/// 受け取り・交換のあとに出す案内（文言と、うまくいったかどうか）。
typedef EggNotice = ({String message, bool isSuccess});

/// プレミアムたまご便を受け取った結果の案内。
EggNotice premiumEggClaimNotice(PremiumEggClaim claim) {
  if (!claim.anyGranted) {
    return (message: claim.reason.failureMessage, isSuccess: false);
  }
  final buffer = StringBuffer(eggsArrivedMessage(claim.granted));
  if (claim.firstEgg) buffer.write('。はじめての1個は少し育った状態です');
  if (claim.isPartial) buffer.write('。残りは、$kEggStorageFullMessage');
  return (message: buffer.toString(), isSuccess: true);
}

/// プレミアムたまご便の間隔の言い方（72時間 →「3日」。割り切れなければ「◯時間」）。
String premiumEggIntervalLabel(int intervalHours) {
  if (intervalHours > 0 && intervalHours % 24 == 0) {
    return '${intervalHours ~/ 24}日';
  }
  return '$intervalHours時間';
}

/// 「たまごを手に入れる」シートの、プレミアムたまご便の行の出し方。
enum PremiumRowKind {
  /// サーバーが加入中と判定していて、受け取れるたまごがある（［受け取る］）。
  claimable,

  /// サーバーが加入中と判定していて、次の1個を待っている（「次は ◯日後」）。
  waiting,

  /// 未加入（課金画面への案内）。
  upsell,

  /// 端末は加入中と言っているが、サーバーにまだ反映されていない（「加入を確認中です」）。
  confirming,
}

/// プレミアムたまご便の行をどう出すか決める。
///
/// [clientPremium] は端末から見た加入状態（購入直後はこちらが先に true になる）。
/// たまごを渡すかどうかはサーバーが決めるので、行の主役はサーバーの判定（[premium]）。
PremiumRowKind premiumRowKindOf({
  required PremiumEggStatus premium,
  required bool clientPremium,
}) {
  if (premium.active) {
    return premium.pending > 0
        ? PremiumRowKind.claimable
        : PremiumRowKind.waiting;
  }
  return clientPremium ? PremiumRowKind.confirming : PremiumRowKind.upsell;
}
