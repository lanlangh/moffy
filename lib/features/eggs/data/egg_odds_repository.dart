import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/config/env.dart';
import '../../../core/error/failure.dart';
import '../../../core/observability/log.dart';
import '../../../core/providers/supabase_provider.dart';
import '../domain/egg_odds_models.dart';

/// 提供割合（`drop_tables` と `app_config`）を読むデータ層。
///
/// どちらも読み取り公開のマスタ（migration 0001 の RLS）。**表示する数字はここで読んだ値**で、
/// 読めないときは例外を投げる（アプリ内の定数で黙って代用すると、サーバーの値を変えたときに
/// 画面だけ古い割合を出し続けるため）。
abstract interface class EggOddsRepository {
  Future<EggOddsTable> load();
}

/// Supabase 本実装。
class SupabaseEggOddsRepository implements EggOddsRepository {
  SupabaseEggOddsRepository(this._client);

  final SupabaseClient _client;

  @override
  Future<EggOddsTable> load() async {
    try {
      final dropRows =
          await _client.from('drop_tables').select('egg_rarity, distribution');
      final dropTableRows = <Map<String, Object?>>[];
      for (final raw in (dropRows as List)) {
        dropTableRows.add((raw as Map).cast<String, Object?>());
      }

      final configRows = await _client.from('app_config').select('key, value');
      final config = <String, Object?>{};
      for (final raw in (configRows as List)) {
        final r = (raw as Map).cast<String, Object?>();
        final key = r['key'];
        if (key is String) config[key] = r['value'];
      }

      final table = EggOddsTable.tryBuild(
        dropTableRows: dropTableRows,
        config: config,
      );
      if (table == null) {
        throw const ServerFailure('提供割合を読み取れませんでした');
      }
      return table;
    } on PostgrestException catch (e, st) {
      Log.e('egg odds fetch failed: ${e.code}', error: e, stack: st);
      throw ServerFailure('提供割合を読み込めませんでした', e);
    }
  }
}

/// モック実装（FORCE_MOCK・Web プレビュー・テスト）。見本の値を返す。
class MockEggOddsRepository implements EggOddsRepository {
  const MockEggOddsRepository();

  @override
  Future<EggOddsTable> load() async => EggOddsTable.sample;
}

/// 提供割合のリポジトリの DI。テストでは override できる。
final eggOddsRepositoryProvider = Provider<EggOddsRepository>((ref) {
  if (Env.useSupabase) {
    return SupabaseEggOddsRepository(ref.read(supabaseClientProvider));
  }
  return const MockEggOddsRepository();
});

/// 提供割合（開くたびに読む。読めなければエラー → 画面で再試行）。
final eggOddsProvider = FutureProvider.autoDispose<EggOddsTable>((ref) {
  return ref.watch(eggOddsRepositoryProvider).load();
});
