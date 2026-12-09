import 'package:flutter_test/flutter_test.dart';
import 'package:moffy/core/constants/economy.dart';
import 'package:moffy/core/constants/egg_supply.dart';
import 'package:moffy/core/sync/finalize_models.dart';
import 'package:moffy/features/eggs/domain/egg_models.dart';
import 'package:moffy/features/eggs/domain/egg_odds_models.dart';
import 'package:moffy/features/eggs/domain/egg_supply_models.dart';
import 'package:moffy/features/quests/data/quest_repository.dart';
import 'package:moffy/features/quests/presentation/widgets/quest_card.dart';

/// たまごの入手（migration 0020）の返事を読むところと、表示の言い方を固定する。
///
/// 信頼境界: 数えるのも渡すのもサーバー。ここで確かめるのは「サーバーの返事（jsonb）を
/// 正しく読めるか」と「読んだ値をどう言葉にするか」だけ。
void main() {
  group('EggSupplyStatus.fromJson（fn_egg_supply_status）', () {
    test('加入中で受け取り待ちがある返事を読む', () {
      final s = EggSupplyStatus.fromJson(<String, Object?>{
        'stamps': {'count': 2, 'required': 3, 'claimable': false},
        'premium': {
          'active': true,
          'pending': 2,
          'first_pending': true,
          'next_at': '2026-12-10T03:00:00Z',
          'interval_hours': 72,
          'max_pending': 5,
          'first_egg_points': 300,
        },
        'gems': {'balance': 40, 'egg_cost': 120},
        'welcome': {'granted': 2},
        'storage': {'count': 4, 'limit': 200},
      });

      expect(s.stamps.count, 2);
      expect(s.stamps.needed, 3);
      expect(s.stamps.claimable, isFalse);
      expect(s.stamps.remaining, 1);

      expect(s.premium.active, isTrue);
      expect(s.premium.pending, 2);
      expect(s.premium.hasPending, isTrue);
      expect(s.premium.isFull, isFalse);
      expect(s.premium.firstPending, isTrue);
      expect(s.premium.nextAt, DateTime.utc(2026, 12, 10, 3));
      expect(s.premium.intervalHours, 72);
      expect(s.premium.maxPending, 5);
      expect(s.premium.firstEggPoints, 300);

      expect(s.gems.balance, 40);
      expect(s.gems.eggCost, 120);
      expect(s.gems.canAfford, isFalse);

      expect(s.welcomeGranted, 2);
      expect(s.storageCount, 4);
      expect(s.storageLimit, 200);
    });

    test('未加入（active=false・next_at=null）を読む', () {
      final s = EggSupplyStatus.fromJson(<String, Object?>{
        'stamps': {'count': 3, 'required': 3, 'claimable': true},
        'premium': {
          'active': false,
          'pending': 0,
          'first_pending': false,
          'next_at': null,
          'interval_hours': 72,
          'max_pending': 5,
          'first_egg_points': 300,
        },
        'gems': {'balance': 120, 'egg_cost': 120},
        'welcome': {'granted': 0},
        'storage': {'count': 20, 'limit': 20},
      });

      expect(s.stamps.claimable, isTrue);
      expect(s.stamps.remaining, 0);
      expect(s.premium.active, isFalse);
      expect(s.premium.hasPending, isFalse);
      expect(s.premium.nextAt, isNull);
      expect(s.gems.canAfford, isTrue);
    });

    test('項目が欠けていても落ちない（未加入・0 として読む）', () {
      final s = EggSupplyStatus.fromJson(const <String, Object?>{});
      expect(s.stamps.count, 0);
      expect(s.stamps.needed, EggSupply.stampsRequired);
      expect(s.premium.active, isFalse);
      expect(s.premium.pending, 0);
      expect(s.gems.balance, 0);
      expect(s.gems.eggCost, EggSupply.gemEggCost);
      expect(s.welcomeGranted, 0);
      expect(s.storageLimit, 0);
    });
  });

  group('受け取り・交換の返事', () {
    test('fn_claim_stamp_egg: 受け取れた', () {
      final r = StampEggClaim.fromJson(<String, Object?>{
        'granted': true,
        'reason': 'granted',
        'egg_id': 'egg-1',
        'stamps': 0,
        'required': 3,
      });
      expect(r.granted, isTrue);
      expect(r.reason, EggClaimReason.granted);
      expect(r.eggId, 'egg-1');
      expect(r.stamps, 0);
      expect(r.needed, 3);
    });

    test('fn_claim_stamp_egg: 置き場所が無い', () {
      final r = StampEggClaim.fromJson(<String, Object?>{
        'granted': false,
        'reason': 'storage_full',
        'egg_id': null,
        'stamps': 3,
        'required': 3,
      });
      expect(r.granted, isFalse);
      expect(r.reason, EggClaimReason.storageFull);
      expect(r.reason.failureMessage, '育成枠か保管庫を空けてから受け取れます');
    });

    test('fn_claim_premium_eggs: 一部だけ置けた', () {
      final r = PremiumEggClaim.fromJson(<String, Object?>{
        'granted': 2,
        'egg_ids': ['a', 'b'],
        'first_egg': true,
        'reason': 'granted',
        'pending': 1,
        'next_at': null,
      });
      expect(r.granted, 2);
      expect(r.eggIds, ['a', 'b']);
      expect(r.firstEgg, isTrue);
      expect(r.anyGranted, isTrue);
      expect(r.isPartial, isTrue);
      expect(r.pending, 1);
      expect(r.nextAt, isNull);
    });

    test('fn_claim_premium_eggs: 未加入', () {
      final r = PremiumEggClaim.fromJson(<String, Object?>{
        'granted': 0,
        'egg_ids': <Object?>[],
        'first_egg': false,
        'reason': 'not_premium',
        'pending': 0,
        'next_at': null,
      });
      expect(r.anyGranted, isFalse);
      expect(r.reason, EggClaimReason.notPremium);
    });

    test('fn_buy_premium_egg: 同じ番号の交換が前に済んでいた（replayed）', () {
      final replayed = GemEggPurchase.fromJson(<String, Object?>{
        'granted': true,
        'reason': 'granted',
        'egg_id': 'egg-9',
        'gem_balance': 40,
        'cost': 120,
        'replayed': true,
      });
      expect(replayed.granted, isTrue);
      expect(replayed.replayed, isTrue);
      expect(
        gemEggPurchaseSuccessMessage(replayed),
        'さきほどの交換は完了していました（ジェムは1回ぶんだけ使っています）',
      );

      // キーが無い返事（古い形）は、ふつうの交換として読む。
      final fresh = GemEggPurchase.fromJson(<String, Object?>{
        'granted': true,
        'reason': 'granted',
        'egg_id': 'egg-10',
        'gem_balance': 40,
        'cost': 120,
      });
      expect(fresh.replayed, isFalse);
      expect(gemEggPurchaseSuccessMessage(fresh), 'プレミアムたまごが1個届きました');
    });

    test('fn_buy_premium_egg: ジェムが足りない / 交換できた', () {
      final short = GemEggPurchase.fromJson(<String, Object?>{
        'granted': false,
        'reason': 'insufficient_gems',
        'egg_id': null,
        'gem_balance': 40,
        'cost': 120,
      });
      expect(short.granted, isFalse);
      expect(short.reason, EggClaimReason.insufficientGems);
      expect(short.gemBalance, 40);
      expect(short.cost, 120);

      final ok = GemEggPurchase.fromJson(<String, Object?>{
        'granted': true,
        'reason': 'granted',
        'egg_id': 'egg-9',
        'gem_balance': 0,
        'cost': 120,
      });
      expect(ok.granted, isTrue);
      expect(ok.eggId, 'egg-9');
      expect(ok.gemBalance, 0);
    });

    test('理由の読み取り（知らない値は unknown）', () {
      expect(
        EggClaimReason.fromWire('not_enough_stamps'),
        EggClaimReason.notEnoughStamps,
      );
      expect(
        EggClaimReason.fromWire('nothing_pending'),
        EggClaimReason.nothingPending,
      );
      expect(EggClaimReason.fromWire('unavailable'), EggClaimReason.unavailable);
      expect(EggClaimReason.fromWire('something_new'), EggClaimReason.unknown);
      expect(EggClaimReason.fromWire(null), EggClaimReason.unknown);
      // どの理由にも、空でない案内がある。
      for (final reason in EggClaimReason.values) {
        expect(reason.failureMessage, isNotEmpty);
      }
    });
  });

  group('スタンプの表示', () {
    StampStatus stamps(int count, {bool claimable = false}) =>
        StampStatus(count: count, needed: 3, claimable: claimable);

    test('たまっている数に合わせて「あと◯日」を出す', () {
      expect(stampProgressLabel(stamps(0)), 'あと3日で たまご1個');
      expect(stampProgressLabel(stamps(2)), 'あと1日で たまご1個');
    });

    test('3/3 で止まっているときは「受け取れます」', () {
      expect(
        stampProgressLabel(stamps(3, claimable: true)),
        'たまごを1個受け取れます',
      );
    });

    test('説明文（◎か○の日に1個・そろうと自動で届く）', () {
      final text = eggStampExplanation(3);
      expect(text, contains('◎か○の日'));
      expect(text, contains('3個そろうと'));
      expect(text, contains('自動で届きます'));
      // 数が読めていないときは、数を書かない。
      expect(eggStampExplanation(null), isNot(contains('3個')));
      expect(eggStampExplanation(null), contains('自動で届きます'));
    });
  });

  group('プレミアムたまご便の表示', () {
    final now = DateTime.utc(2026, 12, 7, 9);

    test('次の1個までを切り上げで言う（約束より早い日を言わない）', () {
      expect(
        premiumEggNextLabel(now.add(const Duration(hours: 72)), now),
        '次は 3日後',
      );
      expect(
        premiumEggNextLabel(now.add(const Duration(hours: 40)), now),
        '次は 2日後',
      );
      expect(
        premiumEggNextLabel(now.add(const Duration(hours: 49)), now),
        '次は 3日後',
      );
      expect(
        premiumEggNextLabel(now.add(const Duration(hours: 5)), now),
        '次は 約5時間後',
      );
      expect(
        premiumEggNextLabel(now.subtract(const Duration(minutes: 1)), now),
        'まもなく届きます',
      );
    });

    test('間隔の言い方', () {
      expect(premiumEggIntervalLabel(72), '3日');
      expect(premiumEggIntervalLabel(24), '1日');
      expect(premiumEggIntervalLabel(36), '36時間');
    });

    PremiumEggStatus status({required bool active, int pending = 0}) =>
        PremiumEggStatus(
          active: active,
          pending: pending,
          maxPending: 5,
          intervalHours: 72,
          nextAt: null,
          firstEggPoints: 300,
          firstPending: false,
        );

    test('行の出し分け（加入中 / 未加入 / 確認中）', () {
      // サーバーが加入中と判定 → 受け取り or 待ち。端末の状態は見ない。
      expect(
        premiumRowKindOf(
          premium: status(active: true, pending: 1),
          clientPremium: false,
        ),
        PremiumRowKind.claimable,
      );
      expect(
        premiumRowKindOf(
          premium: status(active: true),
          clientPremium: true,
        ),
        PremiumRowKind.waiting,
      );
      // サーバーは未加入・端末も未加入 → 課金画面への案内。
      expect(
        premiumRowKindOf(
          premium: status(active: false),
          clientPremium: false,
        ),
        PremiumRowKind.upsell,
      );
      // 端末は加入中だが、サーバーにまだ反映されていない → 「確認中」。
      expect(
        premiumRowKindOf(
          premium: status(active: false),
          clientPremium: true,
        ),
        PremiumRowKind.confirming,
      );
    });

    PremiumEggClaim claim({
      required int granted,
      int pending = 0,
      bool firstEgg = false,
      EggClaimReason reason = EggClaimReason.granted,
    }) =>
        PremiumEggClaim(
          granted: granted,
          eggIds: [for (var i = 0; i < granted; i++) 'egg-$i'],
          firstEgg: firstEgg,
          reason: reason,
          pending: pending,
          nextAt: null,
        );

    test('受け取った結果の案内', () {
      final all = premiumEggClaimNotice(claim(granted: 2));
      expect(all.isSuccess, isTrue);
      expect(all.message, 'たまごが2個届きました');

      final first = premiumEggClaimNotice(claim(granted: 1, firstEgg: true));
      expect(first.message, contains('はじめての1個は少し育った状態です'));

      final partial = premiumEggClaimNotice(claim(granted: 1, pending: 2));
      expect(partial.isSuccess, isTrue);
      expect(partial.message, contains('たまごが1個届きました'));
      expect(partial.message, contains(kEggStorageFullMessage));

      final full = premiumEggClaimNotice(
        claim(granted: 0, pending: 2, reason: EggClaimReason.storageFull),
      );
      expect(full.isSuccess, isFalse);
      expect(full.message, kEggStorageFullMessage);
    });
  });

  group('卵のモデル（0020 で足した項目）', () {
    Egg egg(
      String id, {
      int? slot,
      bool main = false,
      String source = 'stamp',
    }) =>
        Egg(
          id: id,
          rarity: EggRarity.normal,
          growthPoints: 0,
          location: slot == null ? EggLocation.storage : EggLocation.incubating,
          slotIndex: slot,
          isActive: main,
          acquiredSource: source,
        );

    test('プレミアムたまごは acquired_source = premium のときだけ', () {
      expect(egg('a', source: 'premium').isPremiumEgg, isTrue);
      expect(egg('b', source: 'stamp').isPremiumEgg, isFalse);
      expect(egg('c', source: 'welcome').isPremiumEgg, isFalse);
      expect(
        Egg.fromJson(<String, Object?>{
          'id': 'x',
          'rarity': 'epic',
          'growth_points': 300,
          'location': 'incubating',
          'slot_index': 2,
          'is_active': false,
          'acquired_source': 'premium',
        }).isPremiumEgg,
        isTrue,
      );
    });

    EggsState stateOf(List<Egg?> slots) => EggsState(
          incubatorSlots: slots,
          storage: const [],
          pooledPoints: 0,
          isOffline: false,
          params: EconomyParams.defaults,
        );

    test('メインの卵を保管庫へ戻すと、残りの枠番号が小さい卵がメインになる', () {
      final s = stateOf([
        egg('main', slot: 1, main: true),
        null,
        egg('third', slot: 3),
      ]);
      expect(s.nextMainAfterStoring('main')?.id, 'third');

      final three = stateOf([
        egg('first', slot: 1),
        egg('main', slot: 2, main: true),
        egg('third', slot: 3),
      ]);
      expect(three.nextMainAfterStoring('main')?.id, 'first');
    });

    test('メイン以外を戻すとき・ほかに卵が無いときは、何もしない', () {
      final s = stateOf([
        egg('main', slot: 1, main: true),
        egg('other', slot: 2),
        null,
      ]);
      expect(s.nextMainAfterStoring('other'), isNull);
      expect(s.nextMainAfterStoring('missing'), isNull);

      final alone = stateOf([egg('main', slot: 1, main: true), null, null]);
      expect(alone.nextMainAfterStoring('main'), isNull);
      expect(alone.hasEmptySlot, isTrue);
    });

    test('孵化の返事の welcome_eggs（はじめの補充）を読む。無ければ 0', () {
      Map<String, Object?> json({Object? welcome}) => <String, Object?>{
            'species': <String, Object?>{
              'id': 'slime_01',
              'family': 'slime',
              'rarity': 'common',
              'name': 'ぷるりん',
              'sort_order': 1,
            },
            'is_shiny': false,
            'is_new_dex_entry': true,
            'from_egg_id': 'egg_1',
            if (welcome != null) 'welcome_eggs': welcome,
          };
      expect(HatchResult.fromJson(json(welcome: 2)).welcomeEggs, 2);
      expect(HatchResult.fromJson(json()).welcomeEggs, 0);
    });
  });

  group('確定・最初の卵保証の返事（0020 で足した項目）', () {
    test('fn_finalize_day: スタンプがそろって1個、補充で2個', () {
      final r = FinalizeDayResult.fromJson(<String, Object?>{
        'finalized': true,
        'stage': 'confirmed',
        'egg_stamps': {
          'count': 0,
          'required': 3,
          'added': true,
          'egg_granted': true,
          'egg_id': 'egg-1',
        },
        'welcome_eggs': 2,
      });
      expect(r.stampEggGranted, isTrue);
      expect(r.welcomeEggs, 2);
      expect(r.eggsArrived, 3);
    });

    test('fn_finalize_day: スタンプが増えただけ / 項目が無い（古いサーバー）', () {
      final added = FinalizeDayResult.fromJson(<String, Object?>{
        'finalized': true,
        'egg_stamps': {
          'count': 2,
          'required': 3,
          'added': true,
          'egg_granted': false,
          'egg_id': null,
        },
        'welcome_eggs': 0,
      });
      expect(added.stampEggGranted, isFalse);
      expect(added.eggsArrived, 0);

      final legacy = FinalizeDayResult.fromJson(<String, Object?>{
        'finalized': true,
        'stage': 'confirmed',
      });
      expect(legacy.stampEggGranted, isFalse);
      expect(legacy.welcomeEggs, 0);
      expect(legacy.eggsArrived, 0);

      // スタンプの処理が失敗したとき、サーバーは egg_stamps に null を入れる。
      final failed = FinalizeDayResult.fromJson(<String, Object?>{
        'finalized': true,
        'egg_stamps': null,
        'welcome_eggs': 0,
      });
      expect(failed.eggsArrived, 0);
    });

    test('fn_ensure_first_egg: 補充が届いたときの個数を読む', () {
      final r = EnsureFirstEggResult.fromJson(<String, Object?>{
        'granted': true,
        'reason': 'granted',
        'egg_id': 'egg-1',
        'rarity': 'normal',
        'is_first_ever': false,
        'welcome_eggs': 3,
      });
      expect(r.granted, isTrue);
      expect(r.isFirstEver, isFalse);
      expect(r.welcomeEggs, 3);
      expect(EnsureFirstEggResult.notGranted.welcomeEggs, 0);
    });
  });

  group('EggOddsTable.tryBuild（提供割合はサーバーの表から読む）', () {
    List<Map<String, Object?>> rows() => [
          {
            'egg_rarity': 'normal',
            'distribution': {'common': 0.8, 'rare': 0.17, 'sr': 0.027, 'ssr': 0.003},
          },
          {
            'egg_rarity': 'rare',
            'distribution': {'common': 0.55, 'rare': 0.35, 'sr': 0.08, 'ssr': 0.02},
          },
          {
            'egg_rarity': 'epic',
            'distribution': {'common': 0.25, 'rare': 0.45, 'sr': 0.22, 'ssr': 0.08},
          },
          {
            'egg_rarity': 'legend',
            'distribution': {'common': 0.05, 'rare': 0.35, 'sr': 0.4, 'ssr': 0.2},
          },
        ];

    Map<String, Object?> config() => <String, Object?>{
          'egg_drop_distribution': {
            'standard': {'normal': 0.78, 'rare': 0.18, 'epic': 0.035, 'legend': 0.005},
            'premium': {'normal': 0, 'rare': 0.4, 'epic': 0.45, 'legend': 0.15},
            'weekly_quest': {'normal': 0, 'rare': 1, 'epic': 0, 'legend': 0},
          },
          'shiny_rate': 0.02,
        };

    test('そろっていれば読めて、計算した割合が見本と同じになる', () {
      final table = EggOddsTable.tryBuild(
        dropTableRows: rows(),
        config: config(),
      );
      expect(table, isNotNull);
      expect(
        EggOdds.mofiPercentLabels(table!.premiumPerEgg),
        EggSupply.premiumMofiPercentLabels,
      );
      expect(
        EggOdds.mofiPercentLabels(table.standardPerEgg),
        EggSupply.standardMofiPercentLabels,
      );
      expect(
        EggOdds.mofiPercentLabels(table.questRareEgg),
        ['55.0', '35.0', '8.0', '2.0'],
      );
      expect(
        EggOdds.mofiPercentLabels(table.refillNormalEgg),
        ['80.0', '17.0', '2.7', '0.3'],
      );
      expect(EggOdds.ratioLabel(table.premiumSsrRatio), '7.6');
      expect(EggOdds.percentLabel(table.shinyRate), '2.0');
    });

    test('サーバーの値が変われば、表示も変わる（定数を出していない）', () {
      final changed = config()..['shiny_rate'] = 0.05;
      final table = EggOddsTable.tryBuild(
        dropTableRows: rows(),
        config: changed,
      );
      expect(EggOdds.percentLabel(table!.shinyRate), '5.0');
    });

    test('1つでも欠けていたら null（定数で黙って代用しない）', () {
      // たまごのレア度の行が1つ足りない。
      expect(
        EggOddsTable.tryBuild(
          dropTableRows: rows()..removeLast(),
          config: config(),
        ),
        isNull,
      );
      // プレミアムの割合が無い。
      final noPremium = config();
      (noPremium['egg_drop_distribution']! as Map).remove('premium');
      expect(
        EggOddsTable.tryBuild(dropTableRows: rows(), config: noPremium),
        isNull,
      );
      // 色違いの割合が無い。
      expect(
        EggOddsTable.tryBuild(
          dropTableRows: rows(),
          config: config()..remove('shiny_rate'),
        ),
        isNull,
      );
      // 割合の表そのものが無い。
      expect(
        EggOddsTable.tryBuild(
          dropTableRows: rows(),
          config: const <String, Object?>{'shiny_rate': 0.02},
        ),
        isNull,
      );
    });

    test('見本（モック）は、定数と同じ値', () {
      expect(
        EggOdds.mofiPercentLabels(EggOddsTable.sample.premiumPerEgg),
        EggSupply.premiumMofiPercentLabels,
      );
    });
  });

  group('クエストの受け取りに失敗したときの案内', () {
    test('サーバーの理由ごとに、言い方を変える', () {
      expect(questClaimFailureMessage('storage_full'), '育成枠か保管庫を空けてから受け取れます');
      expect(questClaimFailureMessage('quest_expired'), '受け取りの期限が過ぎました');
      expect(questClaimFailureMessage('quest_not_completed'), 'まだ達成していません');
      expect(questClaimFailureMessage('unexpected'), '受け取りに失敗しました');
    });

    test('期限切れの案内は、一覧を読み直す合図と同じ文言', () {
      expect(questClaimFailureMessage('quest_expired'), kQuestExpiredMessage);
    });

    test('「連続をキープ」の未達は「今日まだ」と言わない', () {
      expect(kStreakKeepPendingLabel, '昨日の結果で決まります');
      expect(kStreakKeepPendingLabel, isNot(contains('今日')));
    });
  });
}
