import 'package:flutter_riverpod/flutter_riverpod.dart';

/// 「たまごが◯個届きました」を出すための合図（まだ知らせていない、届いたたまごの数）。
///
/// たまごは画面の無い場所でも届く（migration 0020）:
///   * 前日分の確定（`fn_finalize_day`）で、スタンプがそろった1個や「はじめの補充」が届く。
///     発火元は [SyncService]。
///   * 入手の状態を読んだとき（`fn_egg_supply_status`）に「はじめの補充」が届く。
///     発火元は features 側の EggSupplyController。
///
/// 届いた数をここに足し、たまごタブが案内を出したら 0 に戻す。
/// core は「合図」だけを公開する（[dayFinalizedTickProvider] と同じ分担）。
final eggArrivalNoticeProvider = StateProvider<int>((ref) => 0);
