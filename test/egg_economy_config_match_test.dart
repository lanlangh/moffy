import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moffy/core/constants/egg_supply.dart';
import 'package:moffy/core/constants/pricing.dart';

/// 「アプリに書いた数字」＝「サーバーの設定」＝「ストア説明文の案」の番人（1.4.0 / migration 0020）。
///
/// なぜ要るか（一致原則 / docs/design/EGG_ECONOMY_DESIGN.md §3-5）:
///   課金画面は「プレミアムたまごが3日に1個届く」「SSR が出る確率 7.4%（約7.6倍）」と書く。
///   この数字は、サーバーの `app_config` と `drop_tables` が実際に配る値と同じでなければ
///   ならない（違えば、実際より良く見せる表示＝景品表示法の優良誤認になりうる）。
///
/// 期待値は **migration の SQL そのもの**から読む（二重に書くと、片方だけ直して気づけない）。
///   * アプリの定数 → `lib/core/constants/egg_supply.dart` の [EggSupply]
///   * 書いた数字と計算値の一致 → `test/egg_supply_constants_test.dart`（こちらは定数どうし）
///   * 本番DBの値が seed と同じか → `supabase/verify/0020_applied.sql`（適用のときに検査）
void main() {
  const migrationsDir = 'supabase/migrations';
  final sql0001 = File('$migrationsDir/0001_init.sql').readAsStringSync();
  final sql0010 = File('$migrationsDir/0010_storage_cap.sql').readAsStringSync();
  final sql0020 = File('$migrationsDir/0020_egg_economy.sql').readAsStringSync();

  /// `('key', '<json>'::jsonb,` の形で seed された app_config の値を探す正規表現。
  /// 関数の中の読み取り（`public.cfg('key', '{}'::jsonb)`）は seed ではないので、
  /// 直前が英数字・`_`・`.` のものは拾わない。
  RegExp seedPattern(String key) =>
      RegExp("(?<![\\w.])\\('${RegExp.escape(key)}',\\s*'([^']*)'::jsonb");

  /// seed された app_config の値を読む。
  /// 見つからない・2か所以上あるときは落とす（正規表現が書式に合っているかの確認を兼ねる）。
  Object? seeded(String sql, String key) {
    final hits = seedPattern(key).allMatches(sql).toList();
    expect(hits, hasLength(1), reason: 'app_config の seed「$key」が1か所だけあること');
    return jsonDecode(hits.single.group(1)!);
  }

  Map<String, Object?> seededMap(String sql, String key) =>
      seeded(sql, key)! as Map<String, dynamic>;

  group('app_config（0020 の seed）＝ EggSupply', () {
    test('育ち方は all_slots（育成枠の卵は3つとも育つ）', () {
      expect(seeded(sql0020, 'egg_growth_mode'), 'all_slots');
    });

    test('スタンプ: 3個でたまご1個・◎と○で1個', () {
      final stamp = seededMap(sql0020, 'egg_stamp');
      expect(stamp['required'], EggSupply.stampsRequired);
      expect(stamp['bands'], ['great', 'good']);
    });

    test('プレミアムたまご便: 72時間に1個・5個まで・はじめての1個は300pt', () {
      final premium = seededMap(sql0020, 'premium_egg');
      expect(premium['interval_hours'], EggSupply.premiumEggIntervalHours);
      expect(premium['max_pending'], EggSupply.premiumEggMaxPending);
      expect(premium['first_egg_points'], EggSupply.premiumFirstEggPoints);
      // 「何時間以内に戻れば続きとみなす」という猶予の設定は持たない（数えるのは加入して
      // いた時間だけ。migration 0020 のトリガーが決める）。
      expect(premium.containsKey('resume_grace_hours'), isFalse);
      // 「3日に1個」と書くので、間隔はちょうど日単位であること。
      expect(EggSupply.premiumEggIntervalHours % 24, 0);
    });

    test('ジェム交換: 120ジェムで1個', () {
      expect(seeded(sql0020, 'gem_egg_cost'), EggSupply.gemEggCost);
      expect(GemEconomy.premiumEggGemCost, EggSupply.gemEggCost);
    });

    test('最初の3個', () {
      expect(
        seededMap(sql0020, 'egg_welcome_fill')['target'],
        EggSupply.welcomeFillTarget,
      );
    });
  });

  group('抽選表（0001 の seed）＝ EggSupply', () {
    test('たまごのレア度の割合（standard / premium）', () {
      final dist = seededMap(sql0001, 'egg_drop_distribution');
      final standard = EggRarityRates.tryParse(dist['standard']);
      final premium = EggRarityRates.tryParse(dist['premium']);
      expect(standard, isNotNull);
      expect(premium, isNotNull);
      expect(standard!.values, EggSupply.standardEggRates.values);
      expect(premium!.values, EggSupply.premiumEggRates.values);
      // プレミアムたまごにノーマルは入らない。
      expect(premium.normal, 0);
    });

    test('たまごのレア度ごとの Mofi の割合（drop_tables 4行）', () {
      final re = RegExp(
        r"\('(normal|rare|epic|legend)',\s*'(\{[^']*\})'::jsonb,\s*1\)",
      );
      final rows = {
        for (final m in re.allMatches(sql0001))
          m.group(1)!: MofiRarityRates.tryParse(jsonDecode(m.group(2)!)),
      };
      expect(rows.keys.toSet(), {'normal', 'rare', 'epic', 'legend'});
      const tables = EggSupply.dropTables;
      expect(rows['normal']!.values, tables.normal.values);
      expect(rows['rare']!.values, tables.rare.values);
      expect(rows['epic']!.values, tables.epic.values);
      expect(rows['legend']!.values, tables.legend.values);
    });

    test('色違い 2%', () {
      expect(seeded(sql0001, 'shiny_rate'), EggSupply.shinyRate);
    });

    test('SQL から読んだ表で計算しても「SSR 7.4%・約7.6倍」になる', () {
      final dist = seededMap(sql0001, 'egg_drop_distribution');
      final re = RegExp(
        r"\('(normal|rare|epic|legend)',\s*'(\{[^']*\})'::jsonb,\s*1\)",
      );
      final rows = {
        for (final m in re.allMatches(sql0001))
          m.group(1)!: MofiRarityRates.tryParse(jsonDecode(m.group(2)!))!,
      };
      final tables = MofiDropTables(
        normal: rows['normal']!,
        rare: rows['rare']!,
        epic: rows['epic']!,
        legend: rows['legend']!,
      );
      final standard = EggRarityRates.tryParse(dist['standard'])!;
      final premium = EggRarityRates.tryParse(dist['premium'])!;

      expect(
        EggOdds.mofiPercentLabels(EggOdds.perEgg(premium, tables)),
        EggSupply.premiumMofiPercentLabels,
      );
      expect(
        EggOdds.percentLabel(EggOdds.perEgg(premium, tables).ssr),
        EggSupply.premiumSsrPercentLabel,
      );
      expect(
        EggOdds.ratioLabel(
          EggOdds.ssrRatio(premium: premium, standard: standard, tables: tables),
        ),
        EggSupply.premiumSsrRatioLabel,
      );
    });
  });

  test('保管枠の上限（0010 の seed）＝ StorageLimits', () {
    expect(seeded(sql0010, 'storage_slots_free'), StorageLimits.freeStorageSlots);
    expect(
      seeded(sql0010, 'storage_slots_premium'),
      StorageLimits.premiumStorageSlots,
    );
  });

  // 上の検査は「seed した migration」だけを読む。あとの migration が値を書き換えると
  // 素通りしてしまうので、「ほかの migration はこれらの値に触っていない」ことも固定する。
  // 値を変える migration を足すときは、EggSupply・課金画面・ストア説明文と、このテストを一緒に直す。
  test('ほかの migration が、たまごの数字と抽選表を書き換えていない', () {
    const seededIn = <String, String>{
      'egg_drop_distribution': '0001_init.sql',
      'shiny_rate': '0001_init.sql',
      'storage_slots_free': '0010_storage_cap.sql',
      'storage_slots_premium': '0010_storage_cap.sql',
      'egg_growth_mode': '0020_egg_economy.sql',
      'egg_welcome_fill': '0020_egg_economy.sql',
      'egg_stamp': '0020_egg_economy.sql',
      'premium_egg': '0020_egg_economy.sql',
      'gem_egg_cost': '0020_egg_economy.sql',
    };
    final files = Directory(migrationsDir)
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.sql'))
        .toList();
    expect(files.length, greaterThanOrEqualTo(20));

    for (final f in files) {
      final name = f.uri.pathSegments.last;
      final sql = f.readAsStringSync();

      // drop_tables に書くのは 0001 だけ。
      if (name != '0001_init.sql') {
        expect(
          RegExp(r'(insert into|update|delete from)\s+public\.drop_tables')
              .hasMatch(sql),
          isFalse,
          reason: '$name が drop_tables を書き換えている',
        );
      }

      // app_config の該当キーを seed・更新するのは、上の表の migration だけ。
      for (final entry in seededIn.entries) {
        if (name == entry.value) continue;
        final key = RegExp.escape(entry.key);
        expect(
          seedPattern(entry.key).hasMatch(sql),
          isFalse,
          reason: '$name が app_config「${entry.key}」を seed している',
        );
        expect(
          RegExp("update\\s+public\\.app_config[^;]*key\\s*=\\s*'$key'")
              .hasMatch(sql),
          isFalse,
          reason: '$name が app_config「${entry.key}」を更新している',
        );
      }
    }
  });

  group('ストア説明文の案（docs/store/play_description.txt）＝ 定数', () {
    final store = File('docs/store/play_description.txt').readAsStringSync();

    test('たまご便の数字（3日に1個・5個まで）', () {
      expect(
        store,
        contains('プレミアムたまごが${EggSupply.premiumEggIntervalDays}日に1個届'),
      );
      expect(store, contains('${EggSupply.premiumEggMaxPending}個まで'));
      expect(store, contains('いっぱいのときは届きません'));
    });

    test('確率（SSR 7.4%・約7.6倍・4つの割合）', () {
      expect(store, contains('${EggSupply.premiumSsrPercentLabel}%'));
      expect(store, contains('約${EggSupply.premiumSsrRatioLabel}倍'));
      const labels = EggSupply.premiumMofiPercentLabels;
      expect(
        store,
        contains(
          'コモン${labels[0]}%／レア${labels[1]}%／SR${labels[2]}%／SSR${labels[3]}%',
        ),
      );
    });

    test('保管枠（20→200）', () {
      expect(
        store,
        contains(
          '${StorageLimits.freeStorageSlots}→${StorageLimits.premiumStorageSlots}',
        ),
      );
    });

    test('実際より良く見せる表現・実装と違う表現が無い', () {
      // 確定しているのは卵のレア度で、生まれる Mofi の34%はコモン。
      expect(store, isNot(contains('確定')));
      // 育成枠の数と育つ速さはプランによらない（1.3.0 までの説明文にあった誤り）。
      expect(store, isNot(contains('並行して育て')));
      expect(store, isNot(contains('準備中')));
    });
  });
}
