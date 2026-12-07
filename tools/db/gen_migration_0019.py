#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""0019_quest_claimable.sql を生成する（既存関数の本体を機械抽出して差し替える）。

なぜスクリプトで作るか（0012 / 0016 / 0018 と同じ作法）:
  quest_condition_met（最新は 0018）/ fn_sync_quests / fn_grant_quest_reward（最新は 0005）は
  セキュリティレビュー済みの長い関数。手で転記すると既存ロジック（fail-closed の3段・
  行ロック・冪等キー・再判定）を取りこぼす。
  ここでは **最新定義をそのまま抽出し、変える箇所だけをアンカー付きで置換**する。
  アンカーが見つからない／複数ある場合は AssertionError で止まる（黙って別物を作らない）。

使い方:
  python3 tools/db/gen_migration_0019.py
  → supabase/migrations/0019_quest_claimable.sql を上書きする。
    出力を直したいときは**このスクリプトを直して再生成**する（SQL を手で編集しない）。
"""
from __future__ import annotations

import io
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
MIG = os.path.join(ROOT, 'supabase', 'migrations')
OUT = os.path.join(MIG, '0019_quest_claimable.sql')


def read(name: str) -> str:
    with io.open(os.path.join(MIG, name), encoding='utf-8') as f:
        return f.read()


def extract_function(sql: str, name: str) -> str:
    """`create or replace function public.<name>(` から直後の `\n$$;` までを返す。"""
    head = 'create or replace function public.%s(' % name
    starts = [m.start() for m in re.finditer(re.escape(head), sql)]
    assert len(starts) == 1, '%s: 定義が %d 個（1個のはず）' % (name, len(starts))
    start = starts[0]
    end = sql.index('\n$$;', start) + len('\n$$;')
    return sql[start:end]


def replace_once(text: str, old: str, new: str, label: str) -> str:
    n = text.count(old)
    assert n == 1, '%s: アンカーが %d 箇所（1箇所のはず）:\n%s' % (label, n, old[:120])
    return text.replace(old, new)


def between(text: str, start_anchor: str, end_anchor: str, label: str):
    """start_anchor の先頭から end_anchor の先頭までの (start, end) を返す。どちらも1回だけ出ること。"""
    assert text.count(start_anchor) == 1, '%s: 開始アンカーが一意でない' % label
    assert text.count(end_anchor) == 1, '%s: 終了アンカーが一意でない' % label
    s = text.index(start_anchor)
    e = text.index(end_anchor)
    assert s < e, '%s: アンカーの順序が逆' % label
    return s, e


# ============================================================================
# quest_condition_met（0018 版を土台に、利用日ベースの条件を「受け取った日」基準へ）
# ============================================================================
def build_quest_condition(src_0018: str) -> str:
    fn = extract_function(src_0018, 'quest_condition_met')

    # (a) 変数を足す
    fn = replace_once(
        fn,
        '  v_period_lo date;\n  v_period_hi date;\n',
        '  v_period_lo date;\n  v_period_hi date;\n'
        '  v_usage_lo  date;   -- ★0019: 利用日（＝台帳の日付）の範囲\n'
        '  v_usage_hi  date;   -- ★0019\n',
        'quest_condition_met/declare')

    # (b) 期間の直後に「利用日の範囲」を作る
    fn = replace_once(
        fn,
        "  v_period_lo := p_period;\n"
        "  if p_kind = 'weekly' then\n"
        "    v_period_hi := p_period + 6;\n"
        "  else\n"
        "    v_period_hi := p_period;\n"
        "  end if;\n",
        "  v_period_lo := p_period;\n"
        "  if p_kind = 'weekly' then\n"
        "    v_period_hi := p_period + 6;\n"
        "  else\n"
        "    v_period_hi := p_period;\n"
        "  end if;\n"
        "\n"
        "  -- ★0019: 利用日ベースの条件は「その期間に**受け取った結果**」で数える。\n"
        "  --   確定できるのは常に前日ぶんだけ（0011 #1 / fn_submit_and_finalize_day）。\n"
        "  --   つまり period D（今日）のデイリーが見るべき結果は利用日 D-1、\n"
        "  --   period P（月曜）の週が受け取る結果は利用日 P-1（前の日曜）〜 P+5（土曜）。\n"
        "  --   0018 までは利用日 = period で引いていたため、デイリーは当日中に絶対に\n"
        "  --   達成にならず、週の pt は日曜ぶんが翌週へ落ちていた。\n"
        "  --   隣の期間と重ならない（利用日 U を数えるのは period U+1 のデイリーと、\n"
        "  --   U+1 を含む週だけ）ので、同じ結果で二重に達成することは無い。\n"
        "  --   孵化（hatch_count）はその場で起きる出来事なので、期間そのまま（v_period_*）。\n"
        "  v_usage_lo := v_period_lo - 1;\n"
        "  v_usage_hi := v_period_hi - 1;\n",
        'quest_condition_met/period')

    # (c) app_under: 利用日 = period - 1
    fn = replace_once(
        fn,
        "        from public.usage_daily\n"
        "       where user_id = p_uid and usage_date = p_period;\n",
        "        from public.usage_daily\n"
        "       where user_id = p_uid and usage_date = v_usage_lo;   -- ★0019\n",
        'quest_condition_met/app_under')

    # (d) reduce_total: 利用日 = period - 1
    fn = replace_once(
        fn,
        "       where u.user_id = p_uid and u.usage_date = p_period;\n",
        "       where u.user_id = p_uid and u.usage_date = v_usage_lo;   -- ★0019\n",
        'quest_condition_met/reduce_total')

    # (e) streak_keep: 直近に確定した利用日 = period - 1
    fn = replace_once(
        fn,
        "       where user_id = p_uid and last_progress_date = p_period;\n",
        "       where user_id = p_uid and last_progress_date = v_usage_lo;   -- ★0019\n",
        'quest_condition_met/streak_keep')

    # (f) points_earn: 台帳の日付（＝利用日）の範囲
    fn = replace_once(
        fn,
        "         and ledger_date between v_period_lo and v_period_hi;\n",
        "         and ledger_date between v_usage_lo and v_usage_hi;   -- ★0019\n",
        'quest_condition_met/points_earn')

    # 取りこぼしの検査: 利用日を period で直接引く箇所が残っていないこと。
    assert 'usage_date = p_period' not in fn, 'quest_condition_met: usage_date = p_period が残っている'
    assert 'last_progress_date = p_period' not in fn, 'quest_condition_met: last_progress_date = p_period が残っている'
    return fn


# ============================================================================
# fn_sync_quests（0005 版を土台に、今期の達成判定と進捗の書き込みを足す）
# ============================================================================
def build_sync_quests(src_0005: str) -> str:
    fn = extract_function(src_0005, 'fn_sync_quests')

    fn = replace_once(
        fn,
        '  v_inserted      integer := 0;\n  v_rowcount      integer := 0;\nbegin\n',
        '  v_inserted      integer := 0;\n  v_rowcount      integer := 0;\n'
        '  v_row           record;        -- ★0019\n'
        '  v_value         integer;       -- ★0019\n'
        '  v_met           boolean;       -- ★0019\n'
        'begin\n',
        'fn_sync_quests/declare')

    fn = replace_once(
        fn,
        "  return jsonb_build_object(\n"
        "    'synced', true,\n",
        "  -- ★0019: 今期のインスタンスをサーバーが評価し、is_completed と進捗を書く。\n"
        "  --   以前は is_completed を立てるのが受取処理（fn_evaluate_quest / fn_grant_quest_reward）\n"
        "  --   だけで、アプリは is_completed のときしか受取ボタンを出さない＝**循環して\n"
        "  --   誰も受け取れなかった**（PostHog の quest_claimed は公開以来 0 件）。\n"
        "  --   進捗（user_quests.progress）を書くコードも無く、バーは常に 0 だった。\n"
        "  --   * 達成は取り消さない（is_completed は false→true のみ / fn_evaluate_quest と同じ）。\n"
        "  --   * ここで立てるのは表示用。付与の可否は fn_grant_quest_reward が受取時に\n"
        "  --     quest_condition_met で**再判定**する（信頼境界は変わらない）。\n"
        "  --   * 1件の評価に失敗しても同期そのものは落とさない（クエスト画面とホームを止めない）。\n"
        "  for v_row in\n"
        "    select uq.id, uq.kind, uq.period_start, uq.is_completed, uq.progress, d.condition\n"
        "      from public.user_quests uq\n"
        "      join public.quest_definitions d on d.id = uq.quest_id\n"
        "     where uq.user_id = v_uid\n"
        "       and ((uq.kind = 'daily'  and uq.period_start = v_daily_period)\n"
        "         or (uq.kind = 'weekly' and uq.period_start = v_weekly_period))\n"
        "  loop\n"
        "    begin\n"
        "      v_value := public.quest_progress_value(\n"
        "        v_uid, v_row.condition, v_row.kind, v_row.period_start);\n"
        "      v_met := public.quest_condition_met(\n"
        "        v_uid, v_row.condition, v_row.kind, v_row.period_start);\n"
        "      if (v_met and not v_row.is_completed)\n"
        "         or v_row.progress is distinct from jsonb_build_object('value', v_value) then\n"
        "        update public.user_quests\n"
        "           set progress = jsonb_build_object('value', v_value),\n"
        "               is_completed = is_completed or v_met,\n"
        "               completed_at = case\n"
        "                 when v_met and not is_completed then now()\n"
        "                 else completed_at end\n"
        "         where id = v_row.id;\n"
        "      end if;\n"
        "    exception when others then\n"
        "      raise warning 'fn_sync_quests: quest evaluation failed (%): %', v_row.id, sqlerrm;\n"
        "    end;\n"
        "  end loop;\n"
        "\n"
        "  return jsonb_build_object(\n"
        "    'synced', true,\n",
        'fn_sync_quests/evaluate')
    return fn


# ============================================================================
# fn_grant_quest_reward（0005 版を土台に、卵の置き場所と連続日数の扱いを直す）
# ============================================================================
def build_grant_quest_reward(src_0005: str) -> str:
    fn = extract_function(src_0005, 'fn_grant_quest_reward')

    # (a) 使わなくなる変数を外し、新しい卵の id を足す
    fn = replace_once(
        fn,
        '  v_streak_cur  integer;\n  v_streak_last date;\nbegin\n',
        '  v_new_egg     uuid;          -- ★0019\n'
        '  v_tz          text;          -- ★0019\n'
        '  v_today       date;          -- ★0019\n'
        'begin\n',
        'fn_grant_quest_reward/declare')

    # (a2) 受取期限: 今期と、1つ前の期間の行だけ受け取れる
    fn = replace_once(
        fn,
        "  -- 定義取得 (condition と reward)。\n",
        "  -- ★0019: 受取期限。**今期と、1つ前の期間**の行だけ受け取れる。\n"
        "  --   付与はその時点の quest_definitions.condition で再判定する。期限が無いと、\n"
        "  --   目標を下げた瞬間（今週1000pt → 300pt など）に**過去の週の行すべて**が\n"
        "  --   さかのぼって達成になり、行の id を直接指定すれば何週ぶんでも受け取れてしまう\n"
        "  --   （公式アプリは今期の行しか受け取らないので、細工した呼び出しだけが通る）。\n"
        "  --   1つ前の期間を残すのは、日付や週をまたいだ直後に、開いたままの画面から\n"
        "  --   受け取る人を弾かないため。期間 D の行は利用日 D-1、期間 D+1 の行は利用日 D を\n"
        "  --   見るので、猶予を残しても同じ結果で二重に払うことは無い。\n"
        "  --   日付の基準は fn_sync_quests と同じ（サーバー時刻 + 登録タイムゾーン）。\n"
        "  select coalesce(timezone, 'Asia/Tokyo') into v_tz\n"
        "    from public.profiles where id = v_uid;\n"
        "  v_today := (now() at time zone coalesce(v_tz, 'Asia/Tokyo'))::date;\n"
        "  if (v_kind = 'daily' and v_period < v_today - 1)\n"
        "     or (v_kind = 'weekly'\n"
        "         and v_period < date_trunc('week', v_today)::date - 7) then\n"
        "    raise exception 'quest_expired' using errcode = '22023';\n"
        "  end if;\n"
        "\n"
        "  -- 定義取得 (condition と reward)。\n",
        'fn_grant_quest_reward/expiry')

    # (b) 報酬の卵: 空いている育成枠 → 保管庫。置けなければ受取そのものを失敗にする。
    fn = replace_once(
        fn,
        "  -- 報酬卵生成 (storage / S6: 自動アクティブ化しない)。\n"
        "  if v_egg_rarity is not null then\n"
        "    insert into public.eggs(user_id, rarity, location, acquired_source)\n"
        "    values (v_uid, v_egg_rarity::public.egg_rarity, 'storage', 'quest');\n"
        "  end if;\n",
        "  -- ★0019: 報酬卵は「空いている育成枠 → 保管庫」の順に置く（fn_place_new_egg）。\n"
        "  --   以前は保管庫へ直接 INSERT していた。保管上限のトリガー（0010）はサーバーが\n"
        "  --   作る卵を満杯のとき**黙って捨てる**（return null）ので、上で reward_granted を\n"
        "  --   立てたあとに卵だけ消え、「受取済みなのに卵が無い」になり得た。\n"
        "  --   置けなかったら例外で全体を巻き戻す（reward_granted も台帳も戻る）。\n"
        "  --   保管庫を空ければ、同じ受取をもう一度できる。\n"
        "  if v_egg_rarity is not null then\n"
        "    v_new_egg := public.fn_place_new_egg(\n"
        "      v_uid, v_egg_rarity::public.egg_rarity, 'quest', 0);\n"
        "    if v_new_egg is null then\n"
        "      raise exception 'storage_full'\n"
        "        using errcode = '23514',\n"
        "              detail  = 'No room for the reward egg; free an incubator slot or storage, then claim again.';\n"
        "    end if;\n"
        "  end if;\n",
        'fn_grant_quest_reward/egg')

    # (c) デイリー受取で連続日数を +1 する旧仕様を外す
    s, e = between(
        fn,
        "  -- S14: デイリー達成日はストリーク維持 (削減プラスと OR)。同日二重加算防止。\n",
        "  return jsonb_build_object(\n    'granted', true,\n",
        'fn_grant_quest_reward/streak')
    removed = fn[s:e]
    assert "if v_kind = 'daily' then" in removed and 'public.streaks' in removed, \
        'fn_grant_quest_reward/streak: 取り除く範囲が想定と違う'
    fn = fn[:s] + (
        "  -- ★0019: デイリーの受取で連続日数を +1 する旧仕様（S14「デイリー達成日は\n"
        "  --   ストリーク維持」）は外した。連続日数は 0018 から日々の評価（◎/○ で +1、\n"
        "  --   △ で 0、計測なしは据え置き）だけで決まる。受取でも +1 すると\n"
        "  --     (1) 同じ1日で二重に増える（確定で +1、受取でもう +1）\n"
        "  --     (2) last_progress_date が「今日」に進み、翌日の確定が「処理済み」と\n"
        "  --         見なして素通りする＝△ の日に 0 へ戻らなくなる\n"
        "  --   受取が一度も成功していなかった（0 件）ので、今まで表に出なかった。\n"
        "\n"
    ) + fn[e:]
    assert 'v_streak_cur' not in fn and 'v_streak_last' not in fn, \
        'fn_grant_quest_reward: 連続日数の変数が残っている'
    return fn


HEADER = r"""-- ============================================================================
-- 0019: クエストを受け取れるようにする（サーバーだけ・アプリ更新なし）
-- ============================================================================
-- 仕様: docs/design/EGG_ECONOMY_DESIGN.md（§1-2 分かったこと / §5 Step 0）
--
-- 何が起きていたか（公開以来、クエストの受け取りは 0 件 / PostHog quest_claimed）:
--   ① アプリは is_completed のときだけ受取ボタンを出す。is_completed を立てるのは
--      受取処理（fn_evaluate_quest / fn_grant_quest_reward）だけ ＝ 循環。進捗も未書込。
--   ② デイリーは「今日の確定結果」を見るが、確定できるのは前日ぶんだけ（0011）。
--   ③ 今週1000pt: 1日の上限 100pt（0018）＝ 週に最大 700pt。届かない。
--   ④ 今週3個孵そう: 育つのは1個・最短5日 ＝ 週に最大 1.4 個。届かない。
--
-- 何を変えるか:
--   データ quest_definitions … 今週1000pt → 今週300pt / 今週3個孵そう → 今週1個孵そう /
--                              デイリー2本の文言を実態（昨日の結果で判定）に合わせる
--   関数   fn_sync_quests        … 今期の達成判定と進捗をサーバーが書く（0005 版を抽出して追記）
--          quest_condition_met   … 利用日ベースの条件を「受け取った日」基準へ（0018 版を抽出して置換）
--          fn_grant_quest_reward … 報酬卵は空き育成枠→保管庫。置けなければ失敗にする /
--                                  デイリー受取で連続日数を +1 する旧仕様を外す /
--                                  受取期限（今期と1つ前の期間だけ）を足す（0005 版を抽出して置換）
--          quest_progress_value  … 進捗バー用の値（新設・内部専用）
--          fn_place_new_egg      … 卵の置き場所を決めて作る（新設・内部専用。本体 0020 でも使う）
--
-- ⚠️ このファイルは tools/db/gen_migration_0019.py が生成する。
--    既存関数の本体は 0005 / 0018 からスクリプトで機械抽出し、★0019 と注記した箇所だけを
--    置換した（手で転記していない）。直すときはスクリプトを直して再生成する。
--
-- 既存データへの影響:
--   * quest_definitions の4行を UPDATE する（title / description / condition。id と reward は不変）。
--   * user_quests は、**適用後に各ユーザーがクエストを読み込んだとき**に、今期の行の
--     progress / is_completed が書かれる（過去の期間の行は触らない）。
--   * 残高・ジェム・卵は、ユーザーが「受け取る」を押すまで動かない。
--   * 公開中のアプリ（1.3.0）はそのまま動く: 関数の引数・戻り値の形は変えていない。
--     題名と説明は DB から読むので、新しい文言がそのまま出る。
--   * 1.3.0 のままでは直せない見た目（次のアプリ更新で直す）:
--       - 育成枠3つと保管庫がすべて満杯で受け取れないとき、理由が出ず、既存の
--         「受け取りに失敗しました」になる（保管庫を空ければ受け取れる）。
--       - 「連続をキープ」が未達のとき「今日まだ」と出る（実際は昨日の結果で決まっている）。
--       - 報酬卵が育成枠に入っても、たまご・ホームの表示は次に読み込むまで変わらない。
--
-- 守れる範囲（0015 / 0018 と同じ前提）:
--   利用時間は端末からの申告なので、細工した端末は ◎ を作れる。ここでいう「サーバーが
--   判定する」は、アプリの「達成した」という主張を信用しないという意味で、利用時間の
--   真正性の証明ではない。
--
-- ロールバック手順（この順で実行すること）:
--   ① ops.snap_0019_functions の def（fn_sync_quests / quest_condition_met /
--      fn_grant_quest_reward の適用前の定義）を流して関数を戻す
--      → revoke all on function public.quest_condition_met(uuid, jsonb, public.quest_kind, date)
--          from public, anon, authenticated; を再掲
--      → revoke all on function public.fn_sync_quests() from public, anon, authenticated;
--        grant execute on function public.fn_sync_quests() to authenticated; を再掲
--      → revoke all on function public.fn_grant_quest_reward(uuid) from public, anon, authenticated;
--        grant execute on function public.fn_grant_quest_reward(uuid) to authenticated; を再掲
--   ② drop function if exists public.quest_progress_value(uuid, jsonb, public.quest_kind, date);
--      drop function if exists public.fn_place_new_egg(uuid, public.egg_rarity, text, integer);
--      （①のあとなら、どこからも呼ばれていない）
--   ③ quest_definitions を ops.snap_0019_quest_definitions の値に戻す
--      （title / description / condition）
--   ④ user_quests.progress に書かれた値は残して無害（旧関数は読まない）。is_completed を
--      戻す必要は無い（付与は受取時に再判定される）。
--
-- 冪等: update は同じ値への上書き / 関数は create or replace / revoke・grant は再実行安全。
-- 適用: .github/workflows/db-apply-0019.yml（手動 / 1トランザクション / 適用前スナップショット）
-- 前提: 0001〜0018 適用済み（0017 は不要）。
-- ============================================================================


-- ----------------------------------------------------------------------------
-- 1. quest_definitions — 達成できる目標と、実態に合った文言へ（データのみ）
-- ----------------------------------------------------------------------------
-- id は変えない（user_quests.quest_id の参照先・アプリの見本データのキー）。reward も変えない。
--
-- 今週300pt: 実データ（1.3.0 以降・結果が1回以上あった 33 人週）で、300pt 以上は 5 週、
--   最大は 540pt。◎ 3 日ぶん＝「週の半分近く、しっかり離れた」が届く線にする。
-- 今週1個孵そう: 育つのは1個・最短5日なので、週に孵せるのは 1 個が現実的な上限。
update public.quest_definitions
   set title = '今週300pt',
       description = '今週届いた結果の合計が300pt（◎なら3日分）',
       condition = '{"type":"points_earn","target":300}'::jsonb
 where id = 'weekly_points_1000';

update public.quest_definitions
   set title = '今週1個孵そう',
       description = '今週中に卵を1個孵化させる',
       condition = '{"type":"hatch_count","target":1}'::jsonb
 where id = 'weekly_hatch_3';

-- デイリーは「きょう届いた結果（＝昨日のぶん）」で判定する（下の quest_condition_met）。
-- 以前の説明「昨日より30分減らす」は 0018 で基準が「ふだんのSNS時間」に変わった時点で
-- 実態と合わなくなっていた。
update public.quest_definitions
   set title = 'ふだんより30分少なく',
       description = '昨日のSNS時間が、ふだんより30分以上少なかった'
 where id = 'daily_reduce_30';

update public.quest_definitions
   set title = '連続をキープ',
       description = '昨日も◎か○で、連続日数が続いた'
 where id = 'daily_streak_keep';


-- ----------------------------------------------------------------------------
-- 2. fn_place_new_egg — 卵の置き場所を決めて作る（新設・内部専用）
-- ----------------------------------------------------------------------------
-- 置き場所: 空いている育成枠（1..3 の小さい番号から）→ 無ければ保管庫。
-- 戻り値: 作った卵の id。**置けなかったら null**（保管庫が上限。0010 のトリガーは
--   サーバーが作る卵を満杯のとき例外にせず捨てるので、returning が空になる）。
--   呼び出し側は null を見て「報酬を消費しない」ほうへ倒すこと。
-- 「空いている育成枠」は、枠番号つきの育成中の卵が居ない番号。アプリは
--   location / slot_index / is_active を直接書ける（0004）ので、枠番号なしの育成中の卵が
--   あり得るが、それは枠を占めていない（アプリも描かない / 0009 の heal が保管庫へ戻す）。
-- is_active: アクティブな卵が1つも無いときだけ立てる（uq_eggs_one_active）。
--   あるときは今のアクティブをそのままにする（＝ホームに出ている卵を勝手に変えない）。
create or replace function public.fn_place_new_egg(
  p_uid    uuid,
  p_rarity public.egg_rarity,
  p_source text,
  p_growth integer default 0)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_slot       integer;
  v_has_active boolean;
  v_growth     integer := greatest(coalesce(p_growth, 0), 0);
  v_id         uuid;
begin
  if p_uid is null or p_rarity is null then
    return null;
  end if;

  -- 同じ人への配置を直列化する（別々の報酬が同時に同じ枠を取り合わない）。
  perform 1 from public.profiles where id = p_uid for update;

  select s into v_slot
    from generate_series(1, 3) as s
   where not exists (
           select 1 from public.eggs e
            where e.user_id = p_uid
              and e.location = 'incubating'
              and e.slot_index = s)
   order by s
   limit 1;

  if v_slot is not null then
    select exists(
             select 1 from public.eggs
              where user_id = p_uid and is_active = true)
      into v_has_active;
    begin
      insert into public.eggs(
        user_id, rarity, growth_points, location, slot_index, is_active, acquired_source)
      values (
        p_uid, p_rarity, v_growth, 'incubating', v_slot, not v_has_active, p_source)
      returning id into v_id;
      return v_id;
    exception when unique_violation then
      -- アプリの直接更新（卵を枠へ入れる操作）と同時に走って枠を取られた。
      -- 落とさず保管庫へ回す（plpgsql の例外ブロックは暗黙 savepoint。失敗した INSERT は戻る）。
      v_id := null;
    end;
  end if;

  insert into public.eggs(user_id, rarity, growth_points, location, acquired_source)
  values (p_uid, p_rarity, v_growth, 'storage', p_source)
  returning id into v_id;
  return v_id;   -- null = 保管庫が上限で置けなかった
end;
$$;

-- 内部専用（definer 関数からだけ呼ぶ。クライアントが呼べると卵を無限に作れる）。
revoke all on function public.fn_place_new_egg(uuid, public.egg_rarity, text, integer)
  from public, anon, authenticated;


"""


PROGRESS_VALUE = r"""-- ----------------------------------------------------------------------------
-- 4. quest_progress_value — 進捗バー用の値（新設・内部専用）
-- ----------------------------------------------------------------------------
-- user_quests.progress = {"value": N} に入れる数。アプリは「N / target」とバーに使う。
--   reduce_total … 減らせた分（ふだん − 昨日。計測なし・未確定は 0）
--   points_earn  … その期間に受け取った結果の合計 pt
--   hatch_count  … その期間に孵化した数
--   streak_keep  … 達成なら 1、未達なら 0
--   app_under    … 使った分（予算メーター。数値でなければ 0）
-- **表示専用**。達成の可否は quest_condition_met が決める（付与の信頼境界はあちら）。
-- 日付の範囲は quest_condition_met と同じ式（★0019 の v_usage_* / v_period_*）。
-- ずれると「バーは満タンなのに受け取れない」になるので、テストで突き合わせる
-- （supabase/tests/quest_claimable_check.sql）。
create or replace function public.quest_progress_value(
  p_uid       uuid,
  p_condition jsonb,
  p_kind      public.quest_kind,
  p_period    date)
returns integer
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_type      text := p_condition->>'type';
  v_package   text := p_condition->>'package';
  v_period_lo date := p_period;
  v_period_hi date := case when p_kind = 'weekly' then p_period + 6 else p_period end;
  v_usage_lo  date;
  v_usage_hi  date;
  v_val       integer;
  v_per_app   jsonb;
  v_tz        text;
begin
  if v_type is null or p_period is null then
    return 0;
  end if;
  v_usage_lo := v_period_lo - 1;
  v_usage_hi := v_period_hi - 1;

  case v_type
    when 'reduce_total' then
      select greatest(b.applied_minutes - u.total_minutes, 0) into v_val
        from public.usage_daily u
        join public.baselines b
          on b.user_id = u.user_id and b.baseline_date = u.usage_date
       where u.user_id = p_uid and u.usage_date = v_usage_lo
         and u.is_finalized = true
         and u.is_measured = true;
      return coalesce(v_val, 0);

    when 'points_earn' then
      select coalesce(sum(amount), 0)::integer into v_val
        from public.point_ledger
       where user_id = p_uid
         and source = 'reduction'
         and ledger_date between v_usage_lo and v_usage_hi;
      return coalesce(v_val, 0);

    when 'hatch_count' then
      select coalesce(timezone, 'Asia/Tokyo') into v_tz
        from public.profiles where id = p_uid;
      select count(*)::integer into v_val
        from public.eggs
       where user_id = p_uid
         and location = 'hatched'
         and hatched_at is not null
         and (hatched_at at time zone coalesce(v_tz, 'Asia/Tokyo'))::date
             between v_period_lo and v_period_hi;
      return coalesce(v_val, 0);

    when 'streak_keep' then
      return case
        when public.quest_condition_met(p_uid, p_condition, p_kind, p_period) then 1
        else 0 end;

    when 'app_under' then
      if v_package is null then
        return 0;
      end if;
      select per_app_minutes into v_per_app
        from public.usage_daily
       where user_id = p_uid and usage_date = v_usage_lo and is_finalized = true;
      if jsonb_typeof(v_per_app -> v_package) is distinct from 'number' then
        return 0;
      end if;
      if (v_per_app ->> v_package)::numeric
           not between 0 and public.cfg_int('daily_minutes_max', 1440) then
        return 0;
      end if;
      return floor((v_per_app ->> v_package)::numeric)::integer;

    else
      return 0;
  end case;
end;
$$;

-- 内部専用（fn_sync_quests からだけ呼ぶ）。
revoke all on function public.quest_progress_value(uuid, jsonb, public.quest_kind, date)
  from public, anon, authenticated;


"""


def main() -> None:
    src_0005 = read('0005_economy_exploit_fix.sql')
    src_0018 = read('0018_egg_pacing_bands.sql')

    parts = [HEADER]

    parts.append("""-- ----------------------------------------------------------------------------
-- 3. quest_condition_met — 利用日ベースの条件を「受け取った日」基準へ
--    （0018 版を機械抽出して置換）
-- ----------------------------------------------------------------------------
""")
    parts.append(build_quest_condition(src_0018))
    parts.append("""

-- 内部専用（0005 / 0015 / 0018 と同方針）。再掲。
revoke all on function public.quest_condition_met(uuid, jsonb, public.quest_kind, date)
  from public, anon, authenticated;


""")
    parts.append(PROGRESS_VALUE)

    parts.append("""-- ----------------------------------------------------------------------------
-- 5. fn_sync_quests — 今期の達成判定と進捗をサーバーが書く
--    （0005 版を機械抽出して追記）
-- ----------------------------------------------------------------------------
""")
    parts.append(build_sync_quests(src_0005))
    parts.append("""

-- クライアントが呼ぶ入口（0005 と同じ）。再掲。
revoke all on function public.fn_sync_quests()
  from public, anon, authenticated;
grant execute on function public.fn_sync_quests() to authenticated;


-- ----------------------------------------------------------------------------
-- 6. fn_grant_quest_reward — 報酬卵の置き場所 / 連続日数の旧仕様を外す
--    （0005 版を機械抽出して置換）
-- ----------------------------------------------------------------------------
""")
    parts.append(build_grant_quest_reward(src_0005))
    parts.append("""

-- クライアントが呼ぶ入口（0002 / 0005 と同じ）。再掲。
revoke all on function public.fn_grant_quest_reward(uuid)
  from public, anon, authenticated;
grant execute on function public.fn_grant_quest_reward(uuid) to authenticated;
""")

    out = ''.join(parts)
    with io.open(OUT, 'w', encoding='utf-8', newline='\n') as f:
        f.write(out)
    print('wrote %s (%d bytes)' % (os.path.relpath(OUT, ROOT), len(out.encode('utf-8'))))


if __name__ == '__main__':
    try:
        main()
    except AssertionError as e:
        print('生成を中止しました: %s' % e, file=sys.stderr)
        sys.exit(1)
