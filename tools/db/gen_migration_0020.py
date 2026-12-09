#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""0020_egg_economy.sql を生成する（既存関数の本体を機械抽出して差し替える）。

なぜスクリプトで作るか（0012 / 0016 / 0018 / 0019 と同じ作法）:
  fn_apply_growth（最新は 0016）/ fn_finalize_day・fn_claim_warmup（0018）/ fn_hatch_egg（0005）/
  fn_ensure_first_egg（0009）/ fn_eggs_enforce_storage_cap（0010）は、どれもレビュー済みの
  長い関数。手で転記すると既存ロジック（冪等キー・行ロック・fail-closed・抽選の順序）を
  取りこぼす。ここでは **最新定義をそのまま抽出し、変える箇所だけをアンカー付きで置換**する。
  アンカーが見つからない／複数ある場合は AssertionError で止まる（黙って別物を作らない）。

使い方:
  python3 tools/db/gen_migration_0020.py        （Windows は py tools/db/gen_migration_0020.py）
  → supabase/migrations/0020_egg_economy.sql を上書きする。
    出力を直したいときは**このスクリプトを直して再生成**する（SQL を手で編集しない）。
    CI（db-sql-test.yml）が「再生成して差分なし」を確かめる。
"""
from __future__ import annotations

import io
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
MIG = os.path.join(ROOT, 'supabase', 'migrations')
OUT = os.path.join(MIG, '0020_egg_economy.sql')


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


def assert_latest_definition(name: str, source_file: str) -> None:
    """土台にする定義が、0020 より前の migration の中で**いちばん新しい定義**であることを確かめる。

    土台のファイル名はこのスクリプトに固定で書いてある。あとから別の migration が同じ関数を
    定義し直していたら、古い定義から作ってしまい、その修正を黙って巻き戻すことになる。
    """
    head = 'create or replace function public.%s(' % name
    defining = []
    for f in sorted(os.listdir(MIG)):
        if not re.match(r'^\d{4}_.*\.sql$', f) or f >= '0020':
            continue
        if head in read(f):
            defining.append(f)
    assert defining, '%s: どの migration にも定義が無い' % name
    assert defining[-1] == source_file, (
        '%s: いちばん新しい定義は %s にある（土台にしているのは %s）。'
        '土台を直してから作り直すこと' % (name, defining[-1], source_file))


def replace_once(text: str, old: str, new: str, label: str) -> str:
    n = text.count(old)
    assert n == 1, '%s: アンカーが %d 箇所（1箇所のはず）:\n%s' % (label, n, old[:160])
    return text.replace(old, new)


# ============================================================================
# fn_apply_growth（0016 版を土台に、枠番号つきの育成卵すべてへ加点）
# ============================================================================
def build_apply_growth(src_0016: str) -> str:
    fn = extract_function(src_0016, 'fn_apply_growth')

    fn = replace_once(
        fn,
        '  v_rowcount     integer := 0;\n  v_inserted     boolean := false;\nbegin\n',
        '  v_rowcount     integer := 0;\n  v_inserted     boolean := false;\n'
        '  v_mode         text;            -- ★0020: all_slots / active_only\n'
        '  v_count        integer := 0;    -- ★0020: 加点した卵の数\n'
        '  v_eggs         jsonb;           -- ★0020: 加点した卵の一覧（表示用）\n'
        'begin\n',
        'fn_apply_growth/declare')

    fn = replace_once(
        fn,
        "  -- 対象卵: 明示指定 or アクティブ卵。\n"
        "  if p_egg_id is not null then\n"
        "    select id into v_egg_id from public.eggs\n"
        "      where id = p_egg_id and user_id = v_uid\n"
        "        and location = 'incubating'\n"
        "      for update;\n"
        "  else\n"
        "    select id into v_egg_id from public.eggs\n"
        "      where user_id = v_uid and is_active = true\n"
        "        and location = 'incubating'\n"
        "      for update;\n"
        "  end if;\n",
        "  -- 対象卵: 明示指定 / ★0020 枠番号つきの育成卵すべて / アクティブ卵。\n"
        "  if p_egg_id is not null then\n"
        "    select id into v_egg_id from public.eggs\n"
        "      where id = p_egg_id and user_id = v_uid\n"
        "        and location = 'incubating'\n"
        "      for update;\n"
        "  else\n"
        "    -- ★0020: 育成枠の卵は3つとも同時に育つ（docs/design/EGG_ECONOMY_DESIGN.md §3-1）。\n"
        "    --   * 加点するのは **枠番号 1〜3 が付いた育成中の卵だけ**。アプリは\n"
        "    --     location / slot_index / is_active を直接書ける（0004）ので、「育成中」だけで\n"
        "    --     数えると枠番号なしの育成卵を何個でも作って育てられる。枠番号つきは\n"
        "    --     uq_eggs_slot で1人3個まで＝最大3個をサーバーが保証する。\n"
        "    --   * 台帳（spend_incubation）は上で1行だけ立てた。ここは同じ処理の中で最大3行を\n"
        "    --     **1文で**更新する。卵ごとにこの関数を呼ぶと、同じ冪等キーで2個目以降が\n"
        "    --     early return（already_applied）になり、1個しか育たない。\n"
        "    --   * 同じ日の pt が二重に入ることは無い（冪等キーは1日1回。枠を入れ替えても増えない）。\n"
        "    --   * app_config.egg_growth_mode = \"active_only\" で 0016 の動き（アクティブ卵1個）に戻せる。\n"
        "    v_mode := coalesce(\n"
        "      public.cfg('egg_growth_mode', '\"all_slots\"'::jsonb) #>> '{}', 'all_slots');\n"
        "    if v_mode <> 'active_only' then\n"
        "      with upd as (\n"
        "        update public.eggs\n"
        "           set growth_points = growth_points + p_points\n"
        "         where user_id = v_uid\n"
        "           and location = 'incubating'\n"
        "           and slot_index between 1 and 3\n"
        "        returning id, growth_points, slot_index, is_active\n"
        "      )\n"
        "      select count(*)::integer,\n"
        "             jsonb_agg(jsonb_build_object(\n"
        "               'egg_id', id, 'slot_index', slot_index, 'growth_after', growth_points)\n"
        "               order by slot_index),\n"
        "             (array_agg(id order by is_active desc, slot_index))[1],\n"
        "             (array_agg(growth_points order by is_active desc, slot_index))[1]\n"
        "        into v_count, v_eggs, v_egg_id, v_growth_after\n"
        "        from upd;\n"
        "      if v_count > 0 then\n"
        "        -- 戻り値の形は 0016 と同じ（applied_to / egg_id / growth_after）。egg_id はメインの卵\n"
        "        -- （無ければ枠番号の小さい卵）。egg_count と eggs は足しただけ（古いアプリは読まない）。\n"
        "        return jsonb_build_object(\n"
        "          'applied_to', 'egg', 'egg_id', v_egg_id, 'growth_after', v_growth_after,\n"
        "          'egg_count', v_count, 'eggs', v_eggs);\n"
        "      end if;\n"
        "      v_egg_id := null;\n"
        "    end if;\n"
        "    -- active_only、または枠番号つきの卵が1つも無いとき: 0016 と同じ（アクティブ卵 → プール）。\n"
        "    select id into v_egg_id from public.eggs\n"
        "      where user_id = v_uid and is_active = true\n"
        "        and location = 'incubating'\n"
        "      for update;\n"
        "  end if;\n",
        'fn_apply_growth/target')

    fn = replace_once(
        fn,
        "      'applied_to', 'egg', 'egg_id', v_egg_id, 'growth_after', v_growth_after);\n",
        "      'applied_to', 'egg', 'egg_id', v_egg_id, 'growth_after', v_growth_after,\n"
        "      'egg_count', 1);   -- ★0020\n",
        'fn_apply_growth/return')
    return fn


# ============================================================================
# fn_finalize_day（0018 版を土台に、スタンプと「最初の3個」を足す）
# ============================================================================
def supply_step(indent: str, band_expr: str) -> str:
    """スタンプと「最初の3個」の手順（字下げと、評価の渡し方だけが呼び出し箇所で違う）。"""
    lines = [
        "-- ★0020: 減らせた日スタンプ（◎か○ の結果1回で1個・3個でたまご1個が自動で届く）と",
        "--   「最初の3個」（孵化したことのある人に1人1回）。",
        "--   * スタンプが増えるのは、この日の pt を**新しく**確定したときだけ（v_inserted。",
        "--     同じ日をもう一度確定しても増えない＝卵の加点と同じ冪等）。計測なしの日は増えない。",
        "--   * 卵を置けなければスタンプは消費しない（required で止まり、空いたら届く）。",
        "--   * ここで失敗しても確定そのものは落とさない（pt と卵の加点は上で済んでいる）。",
        "--     plpgsql の例外ブロックは暗黙 savepoint なので、失敗したぶんだけ戻る。",
        "--   * ただしスタンプは、一時的な失敗（デッドロック・ロック待ちの時間切れ・直列化の失敗）",
        "--     だけは握らずに確定ごと失敗させる。握ると pt だけが確定して、その日のスタンプは",
        "--     二度と付かない（次の確定は v_inserted = false）。アプリは確定をやり直すので、",
        "--     やり直しで pt もスタンプも一緒に付く。「最初の3個」は次の呼び出しで届くので握ってよい。",
        "begin",
        "  v_stamp := public.fn_egg_stamp_progress(v_uid, " + band_expr + ");",
        "exception",
        "  when deadlock_detected or lock_not_available or serialization_failure then",
        "    raise;",
        "  when others then",
        "    raise warning 'fn_finalize_day: stamp step failed: %', sqlerrm;",
        "    v_stamp := 'null'::jsonb;",
        "end;",
        "begin",
        "  v_welcome := public.fn_grant_welcome_eggs(v_uid);",
        "exception when others then",
        "  raise warning 'fn_finalize_day: welcome eggs step failed: %', sqlerrm;",
        "  v_welcome := 0;",
        "end;",
    ]
    return ''.join(indent + line + '\n' for line in lines)


def build_finalize_day(src_0018: str) -> str:
    fn = extract_function(src_0018, 'fn_finalize_day')

    fn = replace_once(
        fn,
        "  v_egg_result    jsonb := 'null'::jsonb;\nbegin\n",
        "  v_egg_result    jsonb := 'null'::jsonb;\n"
        "  v_stamp         jsonb := 'null'::jsonb;   -- ★0020: スタンプの状態\n"
        "  v_welcome       integer := 0;             -- ★0020: 今回届いた「最初の3個」の数\n"
        "begin\n",
        'fn_finalize_day/declare')

    # 計測なしの日: スタンプは増やさない（止まっていた卵の届け直しと「最初の3個」だけ）。
    fn = replace_once(
        fn,
        "    update public.usage_daily\n"
        "      set is_finalized = true,\n"
        "          is_anomaly = false\n"
        "      where user_id = v_uid and usage_date = p_date;\n"
        "    return jsonb_build_object(\n"
        "      'finalized', true,\n"
        "      'points_awarded', 0,\n",
        "    update public.usage_daily\n"
        "      set is_finalized = true,\n"
        "          is_anomaly = false\n"
        "      where user_id = v_uid and usage_date = p_date;\n"
        + supply_step('    ', 'null') +
        "    return jsonb_build_object(\n"
        "      'finalized', true,\n"
        "      'points_awarded', 0,\n",
        'fn_finalize_day/unmeasured-step')

    fn = replace_once(
        fn,
        "      'egg_applied', 'null'::jsonb,\n"
        "      'already_finalized', false\n"
        "    );\n",
        "      'egg_applied', 'null'::jsonb,\n"
        "      'already_finalized', false,\n"
        "      'egg_stamps', v_stamp,       -- ★0020\n"
        "      'welcome_eggs', v_welcome    -- ★0020\n"
        "    );\n",
        'fn_finalize_day/unmeasured-return')

    fn = replace_once(
        fn,
        "    v_egg_result := public.fn_apply_growth(null, v_final_points, p_date, v_idem);\n"
        "  end if;\n",
        "    v_egg_result := public.fn_apply_growth(null, v_final_points, p_date, v_idem);\n"
        "  end if;\n"
        "\n"
        + supply_step('  ', 'case when v_inserted then v_band else null end'),
        'fn_finalize_day/step')

    fn = replace_once(
        fn,
        "    'today_minutes', v_today_minutes\n"
        "  );\n"
        "end;",
        "    'today_minutes', v_today_minutes,\n"
        "    'egg_stamps', v_stamp,       -- ★0020\n"
        "    'welcome_eggs', v_welcome    -- ★0020\n"
        "  );\n"
        "end;",
        'fn_finalize_day/return')

    assert fn.count('fn_egg_stamp_progress') == 2, 'fn_finalize_day: スタンプの呼び出しが2箇所でない'
    assert fn.count('fn_grant_welcome_eggs') == 2, 'fn_finalize_day: 最初の3個の呼び出しが2箇所でない'
    return fn


# ============================================================================
# fn_hatch_egg（0005 版を土台に、メインの卵の自動切り替えと「最初の3個」を足す）
# ============================================================================
def build_hatch_egg(src_0005: str) -> str:
    fn = extract_function(src_0005, 'fn_hatch_egg')

    fn = replace_once(
        fn,
        '  v_is_new       boolean := false;\nbegin\n',
        '  v_is_new       boolean := false;\n'
        '  v_welcome      integer := 0;   -- ★0020: 今回届いた「最初の3個」の数\n'
        'begin\n',
        'fn_hatch_egg/declare')

    fn = replace_once(
        fn,
        "  -- 行ロックで二重孵化防止 (同時2リクエストの片方を待たせる)。\n",
        "  -- ★0020: プロフィール行を先にロックする（ロックの順序を「プロフィール → 卵」にそろえる）。\n"
        "  --   下で「最初の3個」を置くとき fn_place_new_egg がプロフィール行をロックする。\n"
        "  --   確定（fn_finalize_day）は「プロフィール → 卵（加点）」の順なので、こちらが\n"
        "  --   「卵 → プロフィール」だと、同じ人の確定と孵化が重なったときに待ち合いになる。\n"
        "  perform 1 from public.profiles where id = v_uid for update;\n"
        "\n"
        "  -- 行ロックで二重孵化防止 (同時2リクエストの片方を待たせる)。\n",
        'fn_hatch_egg/lock')

    fn = replace_once(
        fn,
        "        hatched_into = v_collection_id\n"
        "    where id = p_egg_id;\n",
        "        hatched_into = v_collection_id\n"
        "    where id = p_egg_id;\n"
        "\n"
        "  -- ★0020: メインの卵（is_active = ホームに出す卵）が居なくなったら、残っている\n"
        "  --   枠番号つきの卵（小さい番号）をメインにする。育ち方には関係しない（0020 から\n"
        "  --   枠番号つきの卵は全部育つ）が、ホームと古いアプリ（1.3.0）は is_active の卵を\n"
        "  --   出すので、放っておくと卵があるのに「巣が空いています」になる。\n"
        "  --   メインが別に居るとき（メインでない卵を孵化した）は何も変えない。\n"
        "  if not exists (\n"
        "    select 1 from public.eggs where user_id = v_uid and is_active = true) then\n"
        "    begin\n"
        "      update public.eggs\n"
        "         set is_active = true\n"
        "       where id = (\n"
        "         select e.id from public.eggs e\n"
        "          where e.user_id = v_uid\n"
        "            and e.location = 'incubating'\n"
        "            and e.slot_index between 1 and 3\n"
        "          order by e.slot_index\n"
        "          limit 1);\n"
        "    exception when unique_violation then\n"
        "      -- アプリの直接更新（メインの切り替え）と同時に走った。孵化は落とさない。\n"
        "      null;\n"
        "    end;\n"
        "  end if;\n"
        "\n"
        "  -- ★0020: 最初の孵化のあと、卵を3個にそろえる（1人1回 / fn_grant_welcome_eggs）。\n"
        "  --   失敗しても孵化は落とさない（次の確定・状態取得でもう一度試す）。\n"
        "  begin\n"
        "    v_welcome := public.fn_grant_welcome_eggs(v_uid);\n"
        "  exception when others then\n"
        "    raise warning 'fn_hatch_egg: welcome eggs step failed: %', sqlerrm;\n"
        "    v_welcome := 0;\n"
        "  end;\n",
        'fn_hatch_egg/after')

    fn = replace_once(
        fn,
        "    'from_egg_id', p_egg_id::text);\n"
        "end;",
        "    'from_egg_id', p_egg_id::text,\n"
        "    'welcome_eggs', v_welcome);   -- ★0020\n"
        "end;",
        'fn_hatch_egg/return')
    return fn


# ============================================================================
# fn_ensure_first_egg（0009 版を土台に、「最初の3個」を先に試す）
# ============================================================================
def build_ensure_first_egg(src_0009: str) -> str:
    fn = extract_function(src_0009, 'fn_ensure_first_egg')

    fn = replace_once(
        fn,
        '  v_first_ever  boolean := false;\nbegin\n',
        '  v_first_ever  boolean := false;\n'
        '  v_welcome     integer := 0;   -- ★0020: 今回届いた「最初の3個」の数\n'
        'begin\n',
        'fn_ensure_first_egg/declare')

    fn = replace_once(
        fn,
        "  -- 防御的正規化 (heal) — 詳細は上のヘッダ参照。正常経路では no-op。\n",
        "  -- ★0020: プロフィール行を先にロックする（ロックの順序を「プロフィール → 卵」にそろえる。\n"
        "  --   fn_hatch_egg の ★0020 と同じ理由）。\n"
        "  perform 1 from public.profiles where id = v_uid for update;\n"
        "\n"
        "  -- 防御的正規化 (heal) — 詳細は上のヘッダ参照。正常経路では no-op。\n",
        'fn_ensure_first_egg/lock')

    fn = replace_once(
        fn,
        "  -- guard (= 「空」の SSOT): 本人が「未孵化の卵 (育成枠 or 保管枠)」を1つでも持つか。\n",
        "  -- ★0020: 孵化したことのある人には、先に「最初の3個」を試す（1人1回）。\n"
        "  --   届けば下の guard が「卵あり」になり、ノーマル1個の補充は起きない。\n"
        "  --   古いアプリ（1.3.0）は巣が完全に空のときだけこの関数を呼ぶ。\n"
        "  begin\n"
        "    v_welcome := public.fn_grant_welcome_eggs(v_uid);\n"
        "  exception when others then\n"
        "    raise warning 'fn_ensure_first_egg: welcome eggs step failed: %', sqlerrm;\n"
        "    v_welcome := 0;\n"
        "  end;\n"
        "\n"
        "  -- guard (= 「空」の SSOT): 本人が「未孵化の卵 (育成枠 or 保管枠)」を1つでも持つか。\n",
        'fn_ensure_first_egg/welcome')

    fn = replace_once(
        fn,
        "    return jsonb_build_object(\n"
        "      'granted', false,\n"
        "      'reason', 'already_has_egg',\n"
        "      'egg_id', v_egg_id,\n"
        "      'rarity', 'normal',\n"
        "      'is_first_ever', false);\n",
        "    -- ★0020: 「最初の3個」が今回届いたなら granted=true で返す（アプリは granted のとき\n"
        "    --   だけ卵を読み直す）。is_first_ever は false のまま（初回の計測を水増ししない）。\n"
        "    return jsonb_build_object(\n"
        "      'granted', v_welcome > 0,\n"
        "      'reason', case when v_welcome > 0 then 'granted' else 'already_has_egg' end,\n"
        "      'egg_id', v_egg_id,\n"
        "      'rarity', 'normal',\n"
        "      'is_first_ever', false,\n"
        "      'welcome_eggs', v_welcome);\n",
        'fn_ensure_first_egg/return')
    return fn


# ============================================================================
# fn_claim_warmup（0018 版を土台に、最初の卵の置き場所と充当先を直す）
# ============================================================================
def build_claim_warmup(src_0018: str) -> str:
    fn = extract_function(src_0018, 'fn_claim_warmup')

    fn = replace_once(
        fn,
        "      -- 冪等生成: uq_eggs_one_active (部分一意) と uq_eggs_slot に整合する形で1個だけ作る。\n"
        "      insert into public.eggs(\n"
        "        user_id, rarity, location, slot_index, is_active, acquired_source)\n"
        "      values (\n"
        "        v_uid, 'normal', 'incubating', 1, true, 'starter')\n"
        "      returning id into v_egg_id;\n",
        "      -- ★0020: 最初の卵は「空いている育成枠（小さい番号）→ 保管庫」に置く（fn_place_new_egg）。\n"
        "      --   0018 までは育成枠1に固定で INSERT していた。スタンプや報酬の卵が、メインに\n"
        "      --   ならないまま枠1に入っている状態で呼ばれると uq_eggs_slot に当たり、例外処理が\n"
        "      --   無いので初回ボーナスの受け取りごと落ちた。\n"
        "      --   ここに来るのはメインの卵が無いときだけなので、作った卵がメインになる。\n"
        "      --   置けなければ（保管庫まで満杯）null のまま進み、付与 pt は下で\n"
        "      --   「いま育てている卵 → プール」へ回る。\n"
        "      v_egg_id := public.fn_place_new_egg(v_uid, 'normal', 'starter', 0);\n",
        'fn_claim_warmup/egg')

    fn = replace_once(
        fn,
        "      v_target_egg := case when v_mode = 'active' then null else v_egg_id end;\n",
        "      v_target_egg := case when v_mode = 'active' then null else v_egg_id end;\n"
        "      -- ★0020: 初回ボーナスは今までどおり**卵1個だけ**に入れる（設計書 §3-1）。\n"
        "      --   0020 から fn_apply_growth は、対象を指定しないと枠番号つきの育成卵すべてに\n"
        "      --   加点する。ここを null のまま渡すと、初回ボーナスが最大3個に入ってしまう。\n"
        "      --   対象が決まっていないときは、メインの卵（無ければ枠番号の小さい卵）を明示する。\n"
        "      --   育成中の卵が1つも無ければ null のまま＝プールへ（0018 と同じ）。\n"
        "      if v_target_egg is null then\n"
        "        select e.id into v_target_egg\n"
        "          from public.eggs e\n"
        "         where e.user_id = v_uid\n"
        "           and e.location = 'incubating'\n"
        "           and (e.is_active = true or e.slot_index between 1 and 3)\n"
        "         order by e.is_active desc, e.slot_index nulls last\n"
        "         limit 1;\n"
        "      end if;\n",
        'fn_claim_warmup/target')

    assert "'incubating', 1, true, 'starter'" not in fn, 'fn_claim_warmup: 枠1固定の INSERT が残っている'
    return fn


# ============================================================================
# fn_eggs_enforce_storage_cap（0010 版を土台に、加入判定で期限も見る）
# ============================================================================
def build_storage_cap(src_0010: str) -> str:
    fn = extract_function(src_0010, 'fn_eggs_enforce_storage_cap')

    fn = replace_once(
        fn,
        "  select coalesce(\n"
        "           (select e.is_premium from public.entitlements e where e.user_id = new.user_id),\n"
        "           false)\n"
        "    into v_is_premium;\n",
        "  -- ★0020: 期限も見る（is_premium かつ 期限が未来 / fn_is_premium_active）。\n"
        "  --   0010 は is_premium だけを見ていた。失効の通知（EXPIRATION）が届かなかった行や、\n"
        "  --   期限なしで書かれた行があると、解約後も 200 枠のままになる。\n"
        "  v_is_premium := public.fn_is_premium_active(new.user_id);\n",
        'fn_eggs_enforce_storage_cap/premium')
    assert 'e.is_premium from public.entitlements' not in fn, \
        'fn_eggs_enforce_storage_cap: 期限を見ない判定が残っている'
    return fn


HEADER = r"""-- ============================================================================
-- 0020: たまごの配り方とプレミアム（本体 / アプリ 1.4.0 と対）
-- ============================================================================
-- 仕様: docs/design/EGG_ECONOMY_DESIGN.md（§3 案Bの中身 / §4 数値 / §5 Step 1）
--
-- 何を変えるか（オーナー決定 2026-12-07）:
--   * 育成枠の卵は3つとも同時に育つ（全員。1個あたり「毎日◎で5日」は不変）。
--     加点するのは枠番号 1〜3 が付いた育成中の卵だけ。
--   * 卵の入口: 減らせた日スタンプ（◎か○ で1個・3個でたまご1個が自動で届く）、
--     最初の孵化のあと卵を3個にそろえる（1人1回）、プレミアムたまご便（加入中は
--     72時間に1個・ためておけるのは5個・はじめての1個は 300pt）、ジェム交換（120）。
--   * 卵のレア度の抽選 app_config.egg_drop_distribution（standard / premium）を実際に使う
--     （これまでどの関数からも読まれていなかった）。
--   * どの入口も、卵を置けたときだけ「受け取り済み」にする（0019 の fn_place_new_egg）。
--   * メインの卵（is_active）が孵化したら、残りの枠番号つきの卵をメインにする。
--   * 加入判定は「is_premium かつ 期限が未来」（保管上限・たまご便）。
--
-- 変更一覧:
--   DDL   profiles.egg_stamps / welcome_eggs_granted_at / premium_egg_last_at / premium_first_egg_at
--         entitlements.premium_since / premium_ended_at（+ トリガー trg_entitlements_premium_since）
--         egg_grants（卵を配った記録。二重付与を防ぐ一意キー。クライアントは読めない）
--   設定  app_config: egg_growth_mode / egg_welcome_fill / egg_stamp / premium_egg / gem_egg_cost
--   既存関数（機械抽出して置換）
--         fn_apply_growth             … 0016 版。対象を指定しないときは枠番号つきの卵すべてへ
--         fn_finalize_day             … 0018 版。スタンプと「最初の3個」を足す
--         fn_claim_warmup             … 0018 版。最初の卵の置き場所 / 初回ボーナスは卵1個だけ
--         fn_hatch_egg                … 0005 版。メインの自動切り替え / 「最初の3個」
--         fn_ensure_first_egg         … 0009 版。「最初の3個」を先に試す
--         fn_eggs_enforce_storage_cap … 0010 版。加入判定で期限も見る
--   新設（内部専用）
--         fn_is_premium_active / fn_roll_egg_rarity / fn_grant_welcome_eggs /
--         fn_egg_stamp_progress / fn_premium_egg_state / fn_entitlements_track_premium_since /
--         fn_cfg_field_int（設定の数値を安全に読む）
--   新設（アプリが呼ぶ入口）
--         fn_egg_supply_status / fn_claim_stamp_egg / fn_claim_premium_eggs / fn_buy_premium_egg
--
-- ⚠️ このファイルは tools/db/gen_migration_0020.py が生成する。
--    既存関数の本体は 0005 / 0009 / 0010 / 0016 / 0018 からスクリプトで機械抽出し、
--    ★0020 と注記した箇所だけを置換した（手で転記していない）。
--    直すときはスクリプトを直して再生成する。
--
-- 公開中のアプリ（1.3.0）との共存:
--   * 既存 RPC の引数は変えていない。戻り値は**キーを足しただけ**（既存のキーと型は同じ）。
--   * 1.3.0 でも卵は3個とも育つ（表示は「待機中」のまま＝見た目だけ古い）。
--     スタンプの卵と「最初の3個」は自動で届く（確定・孵化・卵の保証のときにサーバーが置く）。
--   * プレミアムたまご便とジェム交換は新しい RPC なので、新しいアプリ（1.4.0）から。
--   * **DB が先・アプリが後**。1.4.0 は fn_egg_supply_status などを呼ぶので、0020 より先に
--     出すと「たまごを手に入れる」が読み込みに失敗する。
--
-- 既存データへの影響:
--   * 残高・ジェム・卵の growth_points は、適用の時点では**1行も書き換えない**
--     （列の追加と、加入中の entitlements 行への premium_since の埋めだけ）。
--   * 適用後、各ユーザーの**次の確定・孵化・状態取得**のときに:
--       - 枠番号つきの育成卵すべてに、その日の pt が入る（それまではメインの1個だけ）
--       - 孵化したことのある人に、未孵化の卵が3個になるまで補充される（1人1回）
--       - ◎か○ の日ごとにスタンプが1個たまる（適用前の日はさかのぼらない）
--   * プレミアムたまご便の時計は、加入中の行は適用時刻から数えはじめる（さかのぼらない）。
--     はじめての1個は、適用後に最初に受け取ったときに届く。
--
-- 守れる範囲（0015 / 0018 / 0019 と同じ前提）:
--   利用時間は端末からの申告なので、細工した端末は ◎ を作れる（＝スタンプも作れる）。
--   お金・他のユーザー・ランキングに影響しない範囲の報酬にとどめているので、ここを完全に
--   防ぐ仕組み（端末の正当性の証明など）は入れていない（設計書 §3-4）。
--
-- ロールバック手順（この順で実行すること）:
--   ⓪ いちばん軽い戻し方（関数は触らない）:
--        update public.app_config set value = '"active_only"'::jsonb where key = 'egg_growth_mode';
--        → 育つのがメインの1個だけに戻る。スタンプ・たまご便は止まらない。
--   ① ops.snap_0020_functions の def（fn_apply_growth / fn_finalize_day / fn_claim_warmup /
--      fn_hatch_egg / fn_ensure_first_egg / fn_eggs_enforce_storage_cap の適用前の定義）を流す
--      → 権限を再掲:
--        revoke all on function public.fn_apply_growth(uuid, integer, date, text) from public, anon, authenticated;
--        revoke execute on function public.fn_finalize_day(date) from public, anon, authenticated;
--        grant execute on function public.fn_claim_warmup(integer) to authenticated;
--        grant execute on function public.fn_hatch_egg(uuid) to authenticated;
--        grant execute on function public.fn_ensure_first_egg() to authenticated;
--   ② 新しい入口を落とす（①のあとなら、既存関数からは呼ばれていない）:
--        drop function if exists public.fn_egg_supply_status();
--        drop function if exists public.fn_claim_stamp_egg();
--        drop function if exists public.fn_claim_premium_eggs();
--        drop function if exists public.fn_buy_premium_egg(uuid);
--        drop function if exists public.fn_premium_egg_state(uuid);
--        drop function if exists public.fn_egg_stamp_progress(uuid, text);
--        drop function if exists public.fn_grant_welcome_eggs(uuid);
--        drop function if exists public.fn_roll_egg_rarity(text);
--      ⚠️ 1.4.0 のアプリが公開されたあとに落とすと「たまごを手に入れる」が動かなくなる。
--   ③ drop trigger if exists trg_entitlements_premium_since on public.entitlements;
--      drop function if exists public.fn_entitlements_track_premium_since();
--      drop function if exists public.fn_is_premium_active(uuid);   -- ①のあと（保管上限が使う）
--      drop function if exists public.fn_cfg_field_int(jsonb, text, integer);   -- ②のあと
--      ⚠️ トリガーを落としているあいだは、加入が外れても・入り直しても premium_since /
--         premium_ended_at が動かない。**そのあとで 0020 をもう一度当てるときは、先に**
--           update public.entitlements set premium_since = null, premium_ended_at = null;
--         を流す（当て直しのときの埋め込みが、加入中の行を now() から数え直す）。
--         流さないと、落としていたあいだに外れていた時間まで、たまご便の時計が数える。
--   ④ app_config の新しいキー（egg_growth_mode / egg_welcome_fill / egg_stamp / premium_egg /
--      gem_egg_cost）は残して無害（旧関数は読まない）。
--   ⑤ 追加した列と egg_grants は残して無害。**配った卵は取り上げない**
--      （スタンプ・最初の3個・たまご便で届いた卵はユーザーのもの）。
--
-- 冪等: add column if not exists / create table if not exists / create or replace /
--       drop trigger if exists / on conflict do nothing / revoke・grant は再実行安全。
-- 適用: .github/workflows/db-apply-0020.yml（手動 / 1トランザクション / 適用前スナップショット）
-- 前提: 0001〜0019 適用済み（0017 は不要）。**0019 が先**（fn_place_new_egg を使う）。
-- ============================================================================


-- ----------------------------------------------------------------------------
-- 1. DDL
-- ----------------------------------------------------------------------------
-- 減らせた日スタンプ（0..required）。required に届くと卵1個になって 0 に戻る。
alter table public.profiles
  add column if not exists egg_stamps integer not null default 0
    check (egg_stamps >= 0);
-- 「最初の3個」を配った時刻（1人1回の印）。null = まだ。
alter table public.profiles
  add column if not exists welcome_eggs_granted_at timestamptz;
-- プレミアムたまご便: 最後に届けた配達ぶんの時刻（時計の基準）。null = まだ1個も。
alter table public.profiles
  add column if not exists premium_egg_last_at timestamptz;
-- プレミアムたまご便: はじめての1個（300pt）を届けた時刻（1人1回の印）。null = まだ。
alter table public.profiles
  add column if not exists premium_first_egg_at timestamptz;

comment on column public.profiles.egg_stamps is
  '0020: 減らせた日スタンプ。◎か○ の結果1回で +1、egg_stamp.required でたまご1個（fn_egg_stamp_progress）';
comment on column public.profiles.welcome_eggs_granted_at is
  '0020: 「最初の3個」を配った時刻（1人1回）。fn_grant_welcome_eggs 専管';
comment on column public.profiles.premium_egg_last_at is
  '0020: プレミアムたまご便で最後に届けた配達ぶんの時刻。fn_claim_premium_eggs 専管';
comment on column public.profiles.premium_first_egg_at is
  '0020: プレミアムたまご便のはじめての1個を届けた時刻（1人1回）。fn_claim_premium_eggs 専管';
-- 列権限: profiles の新列はクライアントから書けない（0004 で UPDATE は display_name のみ /
-- 0011 で INSERT は剥奪済み）。読むのは本人 select で可。

-- たまご便の時計の下限。たまご便の時計は「最後に届けた時刻」とこれの遅いほうから数える
-- （解約中のぶんは届かない / 入り直しを繰り返しても 72時間に1個を超えない）。
--   * はじめて加入したとき … 加入した時刻。
--   * 入り直したとき       … 「入り直した時刻 − 前の加入で、受け取らずにたまっていた時間」。
--     ＝数えるのは**加入していた時間だけ**（外れていたあいだは1秒も数えない。前の加入で
--       たまっていたぶんは、入り直したときに続きから数える）。§4 のトリガーが決める。
alter table public.entitlements
  add column if not exists premium_since timestamptz;
comment on column public.entitlements.premium_since is
  '0020: たまご便の時計の下限（trg_entitlements_premium_since が管理）。加入した時刻。入り直したときは「入り直した時刻 − 前の加入でたまっていた時間」';
-- 前の加入が終わった時刻（加入中は null）。入り直したときに「前の加入でたまっていた時間」を
-- 出すために使う。期限（expires_at）だけでは分からない場合がある（期限より前に外された行）。
alter table public.entitlements
  add column if not exists premium_ended_at timestamptz;
comment on column public.entitlements.premium_ended_at is
  '0020: 前の加入が終わった時刻（加入中は null / trg_entitlements_premium_since が管理）';

-- 既に加入中の行は、適用時刻から数えはじめる（さかのぼって配らない）。
update public.entitlements
   set premium_since = now()
 where is_premium = true
   and (expires_at is null or expires_at > now())
   and premium_since is null;

-- 卵を配った記録（監査用 + 二重付与を防ぐ一意キー）。
--   source: welcome（最初の3個）/ stamp / premium（たまご便）/ premium_first（はじめての1個）/ gem
--   grant_key: 受け取り単位の一意キー。たまご便は「配達ぶんの時刻」、最初の3個は通し番号、
--     はじめての1個は1人1つ。プロフィール行のロックと合わせて、同時に2回呼ばれても
--     1回ぶんしか出ないようにする（クエスト報酬の台帳キーと同じ守り方）。
create table if not exists public.egg_grants (
  id         bigint generated always as identity primary key,
  user_id    uuid        not null references auth.users(id) on delete cascade,
  source     text        not null
               check (source in ('welcome', 'stamp', 'premium', 'premium_first', 'gem')),
  grant_key  text        not null unique,
  egg_id     uuid        references public.eggs(id) on delete set null,
  meta       jsonb       not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists idx_egg_grants_user
  on public.egg_grants(user_id, created_at desc);

-- クライアントは読めない・書けない（RLS 有効 + ポリシーなし + 権限なし）。
-- 書くのは definer 関数だけ。退会の物理削除（auth.users の delete）で cascade される。
alter table public.egg_grants enable row level security;
revoke all on public.egg_grants from public, anon, authenticated;
-- id の通し番号も閉じる（Supabase は public の sequence に anon / authenticated の権限を既定で
-- 付ける。テーブルには書けないので実害は無いが、番号を空回しされないようにしておく）。
revoke all on sequence public.egg_grants_id_seq from public, anon, authenticated;

-- 提供割合のページ（アプリ 1.4.0）がクライアントから読む表。0001 の RLS は「だれでも読める」
-- （using (true)）だが、表そのものの読み取り権限は環境の既定値まかせだった。ここで明示する
-- （何度流しても同じ。app_config は今のアプリも読んでいる。drop_tables を読むのは 1.4.0 から）。
grant select on public.drop_tables to authenticated;
grant select on public.app_config  to authenticated;

comment on column public.eggs.acquired_source is
  '入手元: starter（最初の卵・補充）/ quest / stamp / welcome（最初の3個）/ premium（たまご便・ジェム交換）/ standard（旧）';


-- ----------------------------------------------------------------------------
-- 2. app_config（設計書 §4）
-- ----------------------------------------------------------------------------
-- 新しいキーだけを足す（on conflict do nothing = 再適用しても、あとから調整した値を戻さない）。
-- egg_drop_distribution（standard / premium）は 0001 の値をそのまま使う。
insert into public.app_config (key, value, description) values
  ('egg_growth_mode', '"all_slots"'::jsonb,
    '0020 育ち方。all_slots=枠番号つきの育成卵すべてに加点 / active_only=メインの1個だけ（0016 の動き）'),
  ('egg_welcome_fill', '{"target":3}'::jsonb,
    '0020 最初の孵化のあと、未孵化の卵が target 個になるまで補充する（1人1回・ふつうの抽選）'),
  ('egg_stamp', '{"required":3,"bands":["great","good"]}'::jsonb,
    '0020 減らせた日スタンプ。bands の評価1回で1個、required 個でたまご1個（ふつうの抽選）'),
  ('premium_egg', '{"interval_hours":72,"max_pending":5,"first_egg_points":300}'::jsonb,
    '0020 プレミアムたまご便。interval_hours ごとに1個 / ためておけるのは max_pending 個 / はじめての1個は first_egg_points'),
  ('gem_egg_cost', '120'::jsonb,
    '0020 ジェム交換: プレミアムたまご1個に要るジェム')
on conflict (key) do nothing;


-- ----------------------------------------------------------------------------
-- 2b. fn_cfg_field_int — 設定（jsonb のオブジェクト）から整数を安全に読む（内部専用）
-- ----------------------------------------------------------------------------
-- 値が数値でない（文字列・null・キーが無い・オブジェクトでない）ときや、桁があふれるときは
-- p_default を返す。設定の打ち間違い（"72" と文字列で入れた等）で、確定・受け取りが例外で
-- 止まらないようにする。下限・上限の丸めは呼び出し側でやる。
create or replace function public.fn_cfg_field_int(
  p_obj jsonb, p_field text, p_default integer)
returns integer
language plpgsql
immutable
security definer
set search_path = ''
as $$
declare
  v numeric;
begin
  if jsonb_typeof(p_obj -> p_field) is distinct from 'number' then
    return p_default;
  end if;
  v := (p_obj ->> p_field)::numeric;
  if v < -2000000000 or v > 2000000000 then
    return p_default;
  end if;
  return round(v)::integer;
end;
$$;

revoke all on function public.fn_cfg_field_int(jsonb, text, integer)
  from public, anon, authenticated;


-- ----------------------------------------------------------------------------
-- 3. fn_is_premium_active — 加入中か（is_premium かつ 期限が未来 / 内部専用）
-- ----------------------------------------------------------------------------
-- expires_at が null の行は「期限なし」（審査用アカウントの扱い / Webhook の reviewer）。
-- 行が無ければ未加入。保管上限とたまご便が同じ判定を使う。
create or replace function public.fn_is_premium_active(p_uid uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((
    select e.is_premium and (e.expires_at is null or e.expires_at > now())
      from public.entitlements e
     where e.user_id = p_uid), false);
$$;

revoke all on function public.fn_is_premium_active(uuid)
  from public, anon, authenticated;


-- ----------------------------------------------------------------------------
-- 4. premium_since / premium_ended_at の管理（entitlements のトリガー）
-- ----------------------------------------------------------------------------
-- entitlements を書くのは Webhook（service_role）だけ。Webhook は premium_since を送らないので、
-- ここで入れる。決まりは1つ: **たまご便の時計は、加入していた時間だけを数える**。
--   * はじめて加入した（行が無かった / 前の加入の記録が無い）… premium_since = now()
--   * 加入中のまま書き直された（更新・期限の延長）            … 前の値を引き継ぐ
--   * 加入中でなくなった                                      … premium_ended_at に終わった時刻を残す
--       - いま外された（加入中の行に、外す通知が来た）→ now()（通知を受け取った時刻）
--         通知に入っている期限のほうが早くても使わない。now() なら、余計に数えるのは通知の
--         配達が遅れたぶんだけ（ふつう数秒。再送でも80分ほど）。通知の期限を使うと、順序が
--         入れ替わって届いた古い通知で、たまっていたぶんを失わせてしまう。
--       - 期限で切れていた（あとから失効の通知が来た）→ 前の期限（expires_at）
--   * 入り直した（加入中でない → 加入中）
--       premium_since = now() −「前の加入で、受け取らずにたまっていた時間」
--       たまっていた時間 = 前の加入が終わった時刻 − max(最後に届けた時刻, 前の premium_since)
--     ＝外れていたあいだは1秒も数えない。前の加入でたまっていたぶんは、続きから数える。
-- なぜ「入り直したら now() に数え直す」だけにしないか:
--   期限切れから少し遅れて届いた更新（RENEWAL）や、支払いの失敗（BILLING_ISSUE）でいったん
--   外れて払い直した人も「加入中でない → 加入中」を通る。数え直すと、そのたびに、たまって
--   いた配達ぶんが消える。
-- なぜ「前の期限から何時間以内なら続きとみなす」（猶予）にしないか:
--   猶予の中の、加入していなかった時間まで数えてしまう（設計書 §3-5「解約中のぶんは届かない」）。
--   期限より前に外された行（期限が未来のまま）では、外れていた時間を丸ごと数えてしまう。
-- 入り直しても、配達は「72 時間に1個」を超えない（fn_premium_egg_state の基準 =
--   max(最後に届けた時刻, premium_since)。数えるのは加入していた時間だけ）。
-- 購入を別の ID へ移した通知（TRANSFER）で外す行は、Webhook が premium_since を空にする
--   （＝たまっていたぶんは引き継がない。戻ってきたら now() から）。
-- premium_since / premium_ended_at を明示して書いた更新（運用・テスト）はそのまま通す。
-- 設定（app_config）は読まない（設定の打ち間違いで Webhook の書き込みが止まらないように）。
create or replace function public.fn_entitlements_track_premium_since()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_now        timestamptz := now();
  v_new_active boolean;
  v_old_active boolean;
  v_end        timestamptz;   -- 前の加入が終わった時刻
  v_last       timestamptz;   -- 最後に届けた配達ぶんの時刻
  v_from       timestamptz;   -- 前の加入で、時計が数えはじめた時刻
begin
  v_new_active := new.is_premium and (new.expires_at is null or new.expires_at > v_now);

  if tg_op = 'INSERT' then
    if v_new_active then
      new.premium_since := coalesce(new.premium_since, v_now);
      new.premium_ended_at := null;
    end if;
    return new;
  end if;

  v_old_active := old.is_premium and (old.expires_at is null or old.expires_at > v_now);

  -- 加入中でない行: 終わった時刻だけ残す（premium_since は触らない）。
  if not v_new_active then
    if new.premium_ended_at is not distinct from old.premium_ended_at then
      if v_old_active then
        new.premium_ended_at := v_now;            -- いま外された
      elsif old.premium_ended_at is null and old.is_premium and old.expires_at is not null then
        new.premium_ended_at := old.expires_at;   -- 期限で切れていた（期限 <= 今）
      end if;
    end if;
    return new;
  end if;

  -- ここから先は加入中の行。
  new.premium_ended_at := null;

  -- 明示して書き換えた（運用・テスト）ときは尊重する。
  if new.premium_since is distinct from old.premium_since and new.premium_since is not null then
    return new;
  end if;

  -- 加入中のまま書き直された（更新・期限の延長）: 引き継ぐ。
  if v_old_active then
    new.premium_since := coalesce(old.premium_since, v_now);
    return new;
  end if;

  -- 入り直した。前の加入の記録が無ければ、今から数える。
  v_end := coalesce(old.premium_ended_at,
                    case when old.is_premium then old.expires_at end);
  if old.premium_since is null or v_end is null then
    new.premium_since := v_now;
    return new;
  end if;

  -- 前の加入で、受け取らずにたまっていた時間を引き継ぐ。
  --   プロフィール行をロックして読む（受け取りの途中の値を読まない）。受け取り側は
  --   「プロフィール → entitlements は読むだけ」なので、ロックの待ち合いにはならない。
  select p.premium_egg_last_at into v_last
    from public.profiles p
   where p.id = new.user_id
     for update;
  v_from := greatest(coalesce(v_last, old.premium_since), old.premium_since);
  v_end  := least(v_end, v_now);
  if v_end > v_from then
    new.premium_since := v_now - (v_end - v_from);
  else
    new.premium_since := v_now;
  end if;
  return new;
end;
$$;

drop trigger if exists trg_entitlements_premium_since on public.entitlements;
create trigger trg_entitlements_premium_since
  before insert or update on public.entitlements
  for each row execute function public.fn_entitlements_track_premium_since();

revoke all on function public.fn_entitlements_track_premium_since()
  from public, anon, authenticated;


-- ----------------------------------------------------------------------------
-- 5. fn_roll_egg_rarity — 卵のレア度の抽選（内部専用）
-- ----------------------------------------------------------------------------
-- app_config.egg_drop_distribution[p_table] の重みで抽選する。
--   standard … スタンプ・最初の3個（ノーマル78 / レア18 / エピック3.5 / レジェンド0.5 %）
--   premium  … たまご便・ジェム交換（レア40 / エピック45 / レジェンド15 %）
-- 合計が 1 でなくても重みの比で引く（設定の打ち間違いで「余りが全部レジェンド」にならない）。
-- 設定が読めない・重みが全部 0 のときは、いちばん低いレア度へ倒す（standard=ノーマル /
-- premium=レア）。random() はサーバーだけ（クライアントは抽選しない）。
create or replace function public.fn_roll_egg_rarity(p_table text)
returns public.egg_rarity
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_names text[] := array['normal', 'rare', 'epic', 'legend'];
  v_dist  jsonb;
  v_w     numeric[] := array[0, 0, 0, 0]::numeric[];
  v_total numeric := 0;
  v_roll  numeric;
  v_cum   numeric := 0;
  v_floor public.egg_rarity :=
    case when p_table = 'premium' then 'rare' else 'normal' end::public.egg_rarity;
begin
  v_dist := public.cfg('egg_drop_distribution', '{}'::jsonb) -> p_table;
  if v_dist is null or jsonb_typeof(v_dist) <> 'object' then
    return v_floor;
  end if;
  for i in 1..4 loop
    if jsonb_typeof(v_dist -> v_names[i]) = 'number' then
      v_w[i] := greatest((v_dist ->> v_names[i])::numeric, 0);
    end if;
    v_total := v_total + v_w[i];
  end loop;
  if v_total <= 0 then
    return v_floor;
  end if;

  v_roll := random() * v_total;   -- [0, total)
  for i in 1..4 loop
    v_cum := v_cum + v_w[i];
    if v_w[i] > 0 and v_roll < v_cum then
      return v_names[i]::public.egg_rarity;
    end if;
  end loop;
  -- 端数で抜けたとき: 重みのある最後の区分。
  for i in reverse 4..1 loop
    if v_w[i] > 0 then
      return v_names[i]::public.egg_rarity;
    end if;
  end loop;
  return v_floor;
end;
$$;

revoke all on function public.fn_roll_egg_rarity(text)
  from public, anon, authenticated;


-- ----------------------------------------------------------------------------
-- 6. fn_grant_welcome_eggs — 最初の孵化のあと、卵を3個にそろえる（内部専用・1人1回）
-- ----------------------------------------------------------------------------
-- 条件: 孵化したことがある／まだ配っていない。未孵化の卵（育成枠＋保管庫）が
--   egg_welcome_fill.target 個になるまで、ふつうの抽選の卵を足す。
-- 既に target 個以上持っている人は 0 個で「配った」ことにする（あとで減っても配り直さない）。
-- 置けなかったぶんがあるときは「配った」ことにしない（設計書 §3-2「卵を置けたときだけ受け取り
--   済みにする」）。置けたぶんだけ記録し、次の呼び出しで続きを置く。配るのは通算 target 個まで
--   （持ち越しているあいだに卵が減っていても、通算の数は増やさない）。
-- 戻り値: 今回置いた卵の数。
-- 呼び出し口: fn_hatch_egg（最初の孵化の直後）/ fn_finalize_day・fn_ensure_first_egg
--   （古いアプリのまま使っている、孵化したことのある人）/ fn_egg_supply_status（新しいアプリ）。
create or replace function public.fn_grant_welcome_eggs(p_uid uuid)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_done   timestamptz;
  v_target integer;
  v_have   integer;
  v_need   integer;
  v_given  integer;   -- これまでに配った「最初の3個」の数（置けずに持ち越したときの続き番号）
  v_rar    public.egg_rarity[];
  v_id     uuid;
  v_n      integer := 0;
begin
  if p_uid is null then
    return 0;
  end if;

  -- プロフィール行をロックして直列化（同時に2回呼ばれても1回ぶん）。
  select welcome_eggs_granted_at into v_done
    from public.profiles where id = p_uid
    for update;
  if not found or v_done is not null then
    return 0;
  end if;

  -- 孵化したことがある人だけ（最初の卵を育てている最中の人には、まだ配らない）。
  if not exists (
    select 1 from public.eggs where user_id = p_uid and location = 'hatched') then
    return 0;
  end if;

  v_target := least(greatest(public.fn_cfg_field_int(
    public.cfg('egg_welcome_fill', '{"target":3}'::jsonb), 'target', 3), 0), 3);
  select count(*)::integer into v_have
    from public.eggs
   where user_id = p_uid and location in ('incubating', 'storage');
  select count(*)::integer into v_given
    from public.egg_grants
   where user_id = p_uid and source = 'welcome';
  -- 足りない数。通算で target 個までしか配らない。
  v_need := greatest(least(v_target - v_have, v_target - v_given), 0);

  if v_need > 0 then
    -- 先に全部引いて、レア度の高い順に置く（良い卵から育成枠へ入る）。
    select array_agg(t.r order by t.r desc) into v_rar
      from (select public.fn_roll_egg_rarity('standard') as r
              from generate_series(1, v_need)) t;
    for i in 1..v_need loop
      v_id := public.fn_place_new_egg(p_uid, v_rar[i], 'welcome', 0);
      exit when v_id is null;   -- 置き場所が無い（育成枠も保管庫も満杯）
      insert into public.egg_grants(user_id, source, grant_key, egg_id)
      values (p_uid, 'welcome', p_uid::text || ':welcome:' || (v_given + i)::text, v_id);
      v_n := v_n + 1;
    end loop;
  end if;

  -- 置けたときだけ「配った」ことにする（置けなかったぶんは、次の呼び出しで続きを置く）。
  if v_n >= v_need then
    update public.profiles
       set welcome_eggs_granted_at = now()
     where id = p_uid;
  end if;
  return v_n;
end;
$$;

revoke all on function public.fn_grant_welcome_eggs(uuid)
  from public, anon, authenticated;


-- ----------------------------------------------------------------------------
-- 7. fn_egg_stamp_progress — スタンプを進めて、たまったら卵を置く（内部専用）
-- ----------------------------------------------------------------------------
-- p_band: その日の評価（'great' / 'good' / 'poor'）。egg_stamp.bands に入っていれば +1。
--   null なら増やさない（たまっているスタンプの卵を置き直すだけ）。
-- スタンプは required で頭打ち（置き場所が無いあいだは 3/3 で止まる）。
-- 卵を置けたときだけ required を引く（置けなければ消費しない）。
-- 順番: ①たまっているぶんを先に置く → ②その日のスタンプを足す → ③足してたまったら置く。
--   3/3 で止まっていた人が場所を空けたあとの確定で、その日のスタンプを取りこぼさない
--   （先に足そうとすると 3/3 のままで足せず、卵を置いて 0 に戻るだけになる）。
--   1回の呼び出しで置く卵は1個まで。
-- 戻り値: {count, required, added, egg_granted, egg_id}
create or replace function public.fn_egg_stamp_progress(p_uid uuid, p_band text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_cfg      jsonb;
  v_bands    jsonb;
  v_required integer;
  v_stamps   integer;
  v_added    boolean := false;
  v_egg      uuid;
begin
  v_cfg := public.cfg('egg_stamp', '{"required":3,"bands":["great","good"]}'::jsonb);
  v_required := greatest(public.fn_cfg_field_int(v_cfg, 'required', 3), 1);
  v_bands := case when jsonb_typeof(v_cfg -> 'bands') = 'array'
                  then v_cfg -> 'bands' else '["great","good"]'::jsonb end;

  -- プロフィール行をロックして直列化（確定と「受け取る」が重なっても1個ぶん）。
  select egg_stamps into v_stamps
    from public.profiles where id = p_uid
    for update;
  if not found then
    return jsonb_build_object(
      'count', 0, 'required', v_required, 'added', false,
      'egg_granted', false, 'egg_id', null);
  end if;

  -- ① たまっているぶんを先に置く（置けなければ消費しない）。
  if v_stamps >= v_required then
    v_egg := public.fn_place_new_egg(
      p_uid, public.fn_roll_egg_rarity('standard'), 'stamp', 0);
    if v_egg is not null then
      v_stamps := v_stamps - v_required;
      insert into public.egg_grants(user_id, source, grant_key, egg_id)
      values (p_uid, 'stamp', p_uid::text || ':stamp:' || v_egg::text, v_egg);
    end if;
  end if;

  -- ② その日のスタンプを足す（required で頭打ち。①で置けずに 3/3 のままなら増えない）。
  if p_band is not null
     and v_stamps < v_required
     and exists (select 1 from jsonb_array_elements_text(v_bands) b where b = p_band) then
    v_stamps := v_stamps + 1;
    v_added := true;
  end if;

  -- ③ 足してたまったら置く（①で卵を置いた呼び出しでは置かない＝1回の呼び出しで1個まで）。
  if v_added and v_egg is null and v_stamps >= v_required then
    v_egg := public.fn_place_new_egg(
      p_uid, public.fn_roll_egg_rarity('standard'), 'stamp', 0);
    if v_egg is not null then
      v_stamps := v_stamps - v_required;
      insert into public.egg_grants(user_id, source, grant_key, egg_id)
      values (p_uid, 'stamp', p_uid::text || ':stamp:' || v_egg::text, v_egg);
    end if;
  end if;

  update public.profiles
     set egg_stamps = v_stamps
   where id = p_uid;

  return jsonb_build_object(
    'count', v_stamps, 'required', v_required, 'added', v_added,
    'egg_granted', v_egg is not null, 'egg_id', v_egg);
end;
$$;

revoke all on function public.fn_egg_stamp_progress(uuid, text)
  from public, anon, authenticated;


-- ----------------------------------------------------------------------------
-- 8. fn_premium_egg_state — プレミアムたまご便の状態（内部専用・読むだけ）
-- ----------------------------------------------------------------------------
-- 加入中のとき:
--   * はじめての1個（1人1回）がまだなら、すぐ受け取れる（時計は動かさない）。
--   * 配達は、基準 = max(最後に届けた配達ぶんの時刻, 今回の加入が始まった時刻) から
--     interval_hours ごとに1個。ためておけるのは（はじめての1個と合わせて）max_pending 個。
--     上限を超えてたまった時間は捨てる（基準を「今 − たまっている数 × 間隔」に寄せる）。
-- 戻り値: {active, pending, first_pending, due, anchor, next_at,
--          interval_hours, max_pending, first_egg_points}
--   pending = いま受け取れる数（はじめての1個を含む）/ due = 配達ぶんだけの数 /
--   next_at = 次の1個がたまる時刻（未加入・上限いっぱいのときは null）。
create or replace function public.fn_premium_egg_state(p_uid uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_cfg       jsonb;
  v_hours     integer;
  v_max       integer;
  v_first_pts integer;
  v_interval  interval;
  v_now       timestamptz := now();
  v_active    boolean;
  v_since     timestamptz;
  v_last      timestamptz;
  v_first     timestamptz;
  v_anchor    timestamptz;
  v_raw       integer;
  v_room      integer;
  v_due       integer := 0;
  v_next      timestamptz;
  v_first_pending boolean := false;
begin
  v_cfg := public.cfg('premium_egg',
    '{"interval_hours":72,"max_pending":5,"first_egg_points":300}'::jsonb);
  v_hours     := greatest(public.fn_cfg_field_int(v_cfg, 'interval_hours', 72), 1);
  v_max       := greatest(public.fn_cfg_field_int(v_cfg, 'max_pending', 5), 1);
  v_first_pts := greatest(public.fn_cfg_field_int(v_cfg, 'first_egg_points', 300), 0);
  v_interval  := make_interval(hours => v_hours);

  select e.is_premium and (e.expires_at is null or e.expires_at > v_now), e.premium_since
    into v_active, v_since
    from public.entitlements e
   where e.user_id = p_uid;
  v_active := coalesce(v_active, false);

  select premium_egg_last_at, premium_first_egg_at
    into v_last, v_first
    from public.profiles where id = p_uid;

  if not v_active then
    return jsonb_build_object(
      'active', false, 'pending', 0, 'first_pending', false, 'due', 0,
      'anchor', null, 'next_at', null,
      'interval_hours', v_hours, 'max_pending', v_max, 'first_egg_points', v_first_pts);
  end if;

  v_first_pending := (v_first is null);
  v_room := v_max - (case when v_first_pending then 1 else 0 end);

  -- 基準: 加入していなかった時間は数えない（premium_since は §4 のトリガーが、入り直しの
  --   ときに「前の加入でたまっていた時間」だけ手前へ置く）。未来の時刻は今に寄せる。
  v_since  := least(coalesce(v_since, v_now), v_now);
  v_anchor := least(greatest(coalesce(v_last, v_since), v_since), v_now);
  v_raw := floor(extract(epoch from (v_now - v_anchor))
                 / extract(epoch from v_interval))::integer;

  if v_raw >= v_room then
    v_due := greatest(v_room, 0);
    if v_raw > v_room then
      v_anchor := v_now - (v_due * v_interval);   -- 上限を超えてたまった時間は捨てる
    end if;
    v_next := null;                               -- 上限いっぱい（受け取るまで増えない）
  else
    v_due  := greatest(v_raw, 0);
    v_next := v_anchor + ((v_due + 1) * v_interval);
  end if;

  return jsonb_build_object(
    'active', true,
    'pending', v_due + (case when v_first_pending then 1 else 0 end),
    'first_pending', v_first_pending,
    'due', v_due,
    'anchor', v_anchor,
    'next_at', v_next,
    'interval_hours', v_hours, 'max_pending', v_max, 'first_egg_points', v_first_pts);
end;
$$;

revoke all on function public.fn_premium_egg_state(uuid)
  from public, anon, authenticated;


"""


PUBLIC_RPCS = r"""-- ----------------------------------------------------------------------------
-- 15. fn_egg_supply_status — 「たまごを手に入れる」の状態（アプリが呼ぶ入口）
-- ----------------------------------------------------------------------------
-- 1回で返す: スタンプ / たまご便 / ジェム / 保管庫。
-- 副作用: 「最初の3個」を1人1回そろえる（welcome.granted = 今回届いた数）。
create or replace function public.fn_egg_supply_status()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid      uuid := auth.uid();
  v_welcome  integer := 0;
  v_stamps   integer;
  v_gems     integer;
  v_required integer;
  v_state    jsonb;
  v_premium  boolean;
  v_storage  integer;
begin
  if v_uid is null then
    raise exception 'unauthorized' using errcode = '28000';
  end if;

  begin
    v_welcome := public.fn_grant_welcome_eggs(v_uid);
  exception when others then
    raise warning 'fn_egg_supply_status: welcome eggs step failed: %', sqlerrm;
    v_welcome := 0;
  end;

  select egg_stamps, gem_balance into v_stamps, v_gems
    from public.profiles where id = v_uid;
  if not found then
    raise exception 'profile_not_found' using errcode = 'P0002';
  end if;

  -- fn_egg_stamp_progress と同じ読み方（数値でない値は既定値。表示と実際の動きをそろえる）。
  v_required := greatest(public.fn_cfg_field_int(
    public.cfg('egg_stamp', '{"required":3}'::jsonb), 'required', 3), 1);
  v_state   := public.fn_premium_egg_state(v_uid);
  v_premium := public.fn_is_premium_active(v_uid);
  select count(*)::integer into v_storage
    from public.eggs where user_id = v_uid and location = 'storage';

  return jsonb_build_object(
    'stamps', jsonb_build_object(
      'count', v_stamps,
      'required', v_required,
      'claimable', v_stamps >= v_required),
    'premium', jsonb_build_object(
      'active', v_state -> 'active',
      'pending', v_state -> 'pending',
      'first_pending', v_state -> 'first_pending',
      'next_at', v_state -> 'next_at',
      'interval_hours', v_state -> 'interval_hours',
      'max_pending', v_state -> 'max_pending',
      'first_egg_points', v_state -> 'first_egg_points'),
    'gems', jsonb_build_object(
      'balance', v_gems,
      'egg_cost', public.cfg_int('gem_egg_cost', 120)),
    'welcome', jsonb_build_object('granted', v_welcome),
    'storage', jsonb_build_object(
      'count', v_storage,
      'limit', case when v_premium
                    then public.cfg_int('storage_slots_premium', 200)
                    else public.cfg_int('storage_slots_free', 20) end));
end;
$$;

revoke all on function public.fn_egg_supply_status()
  from public, anon, authenticated;
grant execute on function public.fn_egg_supply_status() to authenticated;


-- ----------------------------------------------------------------------------
-- 16. fn_claim_stamp_egg — たまっているスタンプの卵を受け取る（アプリが呼ぶ入口）
-- ----------------------------------------------------------------------------
-- ふだんは確定のときに自動で届く。置き場所が無くて 3/3 で止まった人が、空けたあとに押す。
-- 失敗は例外ではなく reason で返す（not_enough_stamps / storage_full）。
create or replace function public.fn_claim_stamp_egg()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid     uuid := auth.uid();
  v_r       jsonb;
  v_granted boolean;
begin
  if v_uid is null then
    raise exception 'unauthorized' using errcode = '28000';
  end if;

  v_r := public.fn_egg_stamp_progress(v_uid, null);
  v_granted := coalesce((v_r ->> 'egg_granted')::boolean, false);

  return jsonb_build_object(
    'granted', v_granted,
    'reason', case
      when v_granted then 'granted'
      when (v_r ->> 'count')::integer < (v_r ->> 'required')::integer then 'not_enough_stamps'
      else 'storage_full' end,
    'egg_id', v_r -> 'egg_id',
    'stamps', v_r -> 'count',
    'required', v_r -> 'required');
end;
$$;

revoke all on function public.fn_claim_stamp_egg()
  from public, anon, authenticated;
grant execute on function public.fn_claim_stamp_egg() to authenticated;


-- ----------------------------------------------------------------------------
-- 17. fn_claim_premium_eggs — プレミアムたまご便を受け取る（アプリが呼ぶ入口）
-- ----------------------------------------------------------------------------
-- 加入中（is_premium かつ 期限が未来）のときだけ。受け取れるぶんを全部置く。
--   * はじめての1個（1人1回）は first_egg_points（300）まで育った状態で届く。
--   * 配達ぶんは1個ずつ「記録 → 卵を置く」。置けなければその配達ぶんの記録ごと戻して止まる
--     （＝置けたぶんだけ時計が進む。残りは空けてからもう一度）。
--   * 二重付与の守り: プロフィール行のロック（同じ人の呼び出しを直列化）＋
--     egg_grants.grant_key（配達ぶんの時刻 / はじめての1個は1人1つ）の一意制約。
-- 失敗は例外ではなく reason で返す（not_premium / nothing_pending / storage_full）。
create or replace function public.fn_claim_premium_eggs()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid       uuid := auth.uid();
  v_state     jsonb;
  v_interval  interval;
  v_anchor    timestamptz;
  v_due       integer;
  v_slot_at   timestamptz;
  v_key       text;
  v_egg       uuid;
  v_ids       uuid[] := array[]::uuid[];
  v_first     boolean := false;
  v_full      boolean := false;
  v_last_new  timestamptz;
  v_con       text;
begin
  if v_uid is null then
    raise exception 'unauthorized' using errcode = '28000';
  end if;

  -- 同じ人の受け取りを直列化する（この先の読み取りは、先行の受け取りが終わったあとの値）。
  perform 1 from public.profiles where id = v_uid for update;
  if not found then
    raise exception 'profile_not_found' using errcode = 'P0002';
  end if;

  v_state := public.fn_premium_egg_state(v_uid);
  if (v_state ->> 'active')::boolean is not true then
    return jsonb_build_object(
      'granted', 0, 'egg_ids', '[]'::jsonb, 'first_egg', false,
      'reason', 'not_premium', 'pending', 0, 'next_at', null);
  end if;
  if (v_state ->> 'pending')::integer <= 0 then
    return jsonb_build_object(
      'granted', 0, 'egg_ids', '[]'::jsonb, 'first_egg', false,
      'reason', 'nothing_pending', 'pending', 0, 'next_at', v_state -> 'next_at');
  end if;

  v_interval := make_interval(hours => (v_state ->> 'interval_hours')::integer);
  v_anchor   := (v_state ->> 'anchor')::timestamptz;
  v_due      := (v_state ->> 'due')::integer;

  -- はじめての1個（1人1回 / 300pt）。
  if (v_state ->> 'first_pending')::boolean then
    v_key := v_uid::text || ':premium_first';
    begin
      insert into public.egg_grants(user_id, source, grant_key)
      values (v_uid, 'premium_first', v_key);
      v_egg := public.fn_place_new_egg(
        v_uid, public.fn_roll_egg_rarity('premium'), 'premium',
        (v_state ->> 'first_egg_points')::integer);
      if v_egg is null then
        raise exception 'no_room' using errcode = 'MF001';
      end if;
      update public.egg_grants set egg_id = v_egg where grant_key = v_key;
      update public.profiles set premium_first_egg_at = now() where id = v_uid;
      v_ids := v_ids || v_egg;
      v_first := true;
    exception
      when unique_violation then
        -- 「届け済み」と読むのは、配った記録の一意キー（grant_key）に当たったときだけ。
        -- ほかの一意制約なら本当の失敗なので、握らずに受け取りごと失敗させる
        -- （握ると、卵が無いのに「届け済み」の印が付く）。
        get stacked diagnostics v_con = constraint_name;
        if v_con is distinct from 'egg_grants_grant_key_key' then
          raise;
        end if;
        -- 記録上は届け済み（印の列だけが空だった）。印を直して、二度と出さない。
        update public.profiles set premium_first_egg_at = now() where id = v_uid;
      when sqlstate 'MF001' then
        v_full := true;
    end;
  end if;

  -- 配達ぶん（古い順）。
  if not v_full then
    for i in 1..v_due loop
      v_slot_at := v_anchor + (i * v_interval);
      v_key := v_uid::text || ':premium:'
               || to_char(v_slot_at at time zone 'UTC', 'YYYYMMDD"T"HH24MISS');
      begin
        insert into public.egg_grants(user_id, source, grant_key)
        values (v_uid, 'premium', v_key);
        v_egg := public.fn_place_new_egg(
          v_uid, public.fn_roll_egg_rarity('premium'), 'premium', 0);
        if v_egg is null then
          raise exception 'no_room' using errcode = 'MF001';
        end if;
        update public.egg_grants set egg_id = v_egg where grant_key = v_key;
        v_ids := v_ids || v_egg;
      exception
        when unique_violation then
          get stacked diagnostics v_con = constraint_name;
          if v_con is distinct from 'egg_grants_grant_key_key' then
            raise;   -- 配った記録の一意キー以外は本当の失敗（卵なしで時計を進めない）
          end if;
          null;   -- この配達ぶんは届け済み。時計だけ進める。
        when sqlstate 'MF001' then
          v_full := true;
      end;
      exit when v_full;
      v_last_new := v_slot_at;
    end loop;
    if v_last_new is not null then
      update public.profiles set premium_egg_last_at = v_last_new where id = v_uid;
    end if;
  end if;

  -- 受け取ったあとの状態（残りと、次の1個の時刻）。
  v_state := public.fn_premium_egg_state(v_uid);
  return jsonb_build_object(
    'granted', coalesce(array_length(v_ids, 1), 0),
    'egg_ids', to_jsonb(v_ids),
    'first_egg', v_first,
    'reason', case
      when coalesce(array_length(v_ids, 1), 0) > 0 then 'granted'
      when v_full then 'storage_full'
      else 'nothing_pending' end,
    'pending', v_state -> 'pending',
    'next_at', v_state -> 'next_at');
end;
$$;

revoke all on function public.fn_claim_premium_eggs()
  from public, anon, authenticated;
grant execute on function public.fn_claim_premium_eggs() to authenticated;


-- ----------------------------------------------------------------------------
-- 18. fn_buy_premium_egg — ジェムでプレミアムたまご1個（アプリが呼ぶ入口）
-- ----------------------------------------------------------------------------
-- gem_egg_cost（120）ジェムで、プレミアムの抽選の卵を1個。加入していなくても使える。
-- 卵を置けたときだけジェムを引く（同じ処理の中。プロフィール行をロックして二重に引かない）。
-- p_request_id: アプリが「交換する」1回ごとに作る番号。同じ番号をもう一度受け取ったら、
--   前の結果を返して、もう一度は引かない（返事が届かずにやり直したとき・二重に押したときの
--   守り。設計書 §3-2「同時に2回呼ばれても1回ぶんしか出ない。ジェム交換も同じ」）。
--   受け取り単位の一意キー（egg_grants.grant_key）は「本人 + この番号」。
--   番号なし（null）は受け付けない。交換できなかった番号（不足・満杯）は記録しないので、
--   同じ番号であとからやり直せる。
-- 失敗は例外ではなく reason で返す（insufficient_gems / storage_full / unavailable）。
-- 戻り値: {granted, reason, egg_id, gem_balance, cost, replayed}
--   replayed = true は「この番号の交換は前に済んでいる」（今回は何も引いていない）。
-- 引数なしの形（このPRの途中まであった形）は残さない。残すと、番号なしで呼べる入口が
-- 2つめとして残る。
drop function if exists public.fn_buy_premium_egg();
create or replace function public.fn_buy_premium_egg(p_request_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid  uuid := auth.uid();
  v_cost integer;
  v_bal  integer;
  v_egg  uuid;
  v_key  text;
  v_prev public.egg_grants;
begin
  if v_uid is null then
    raise exception 'unauthorized' using errcode = '28000';
  end if;
  if p_request_id is null then
    raise exception 'request_id_required' using errcode = '22023';
  end if;
  v_key := v_uid::text || ':gem:' || p_request_id::text;

  v_cost := public.cfg_int('gem_egg_cost', 120);

  select gem_balance into v_bal
    from public.profiles where id = v_uid
    for update;
  if not found then
    raise exception 'profile_not_found' using errcode = 'P0002';
  end if;

  -- 同じ番号の交換が済んでいれば、前の結果を返す（引かない・卵を作らない）。
  -- プロフィール行のロックのあとで見るので、同時に届いた2回目もここで止まる。
  select * into v_prev from public.egg_grants where grant_key = v_key;
  if found then
    return jsonb_build_object(
      'granted', true, 'reason', 'granted', 'egg_id', v_prev.egg_id,
      'gem_balance', v_bal,
      'cost', coalesce((v_prev.meta ->> 'cost')::integer, v_cost),
      'replayed', true);
  end if;

  -- 値が 0 以下の設定では交換させない（ただで配る事故を防ぐ）。
  if v_cost is null or v_cost < 1 then
    return jsonb_build_object(
      'granted', false, 'reason', 'unavailable', 'egg_id', null,
      'gem_balance', v_bal, 'cost', v_cost, 'replayed', false);
  end if;
  if v_bal < v_cost then
    return jsonb_build_object(
      'granted', false, 'reason', 'insufficient_gems', 'egg_id', null,
      'gem_balance', v_bal, 'cost', v_cost, 'replayed', false);
  end if;

  v_egg := public.fn_place_new_egg(
    v_uid, public.fn_roll_egg_rarity('premium'), 'premium', 0);
  if v_egg is null then
    return jsonb_build_object(
      'granted', false, 'reason', 'storage_full', 'egg_id', null,
      'gem_balance', v_bal, 'cost', v_cost, 'replayed', false);
  end if;

  update public.profiles
     set gem_balance = gem_balance - v_cost
   where id = v_uid
  returning gem_balance into v_bal;

  insert into public.egg_grants(user_id, source, grant_key, egg_id, meta)
  values (v_uid, 'gem', v_key, v_egg, jsonb_build_object('cost', v_cost));

  return jsonb_build_object(
    'granted', true, 'reason', 'granted', 'egg_id', v_egg,
    'gem_balance', v_bal, 'cost', v_cost, 'replayed', false);
end;
$$;

revoke all on function public.fn_buy_premium_egg(uuid)
  from public, anon, authenticated;
grant execute on function public.fn_buy_premium_egg(uuid) to authenticated;
"""


def main() -> None:
    src_0005 = read('0005_economy_exploit_fix.sql')
    src_0009 = read('0009_ensure_first_egg.sql')
    src_0010 = read('0010_storage_cap.sql')
    src_0016 = read('0016_ledger_source_key.sql')
    src_0018 = read('0018_egg_pacing_bands.sql')

    # 土台にする定義が最新であること（0019 までのどれかが定義し直していたら止める）。
    assert_latest_definition('fn_hatch_egg', '0005_economy_exploit_fix.sql')
    assert_latest_definition('fn_ensure_first_egg', '0009_ensure_first_egg.sql')
    assert_latest_definition('fn_eggs_enforce_storage_cap', '0010_storage_cap.sql')
    assert_latest_definition('fn_apply_growth', '0016_ledger_source_key.sql')
    assert_latest_definition('fn_finalize_day', '0018_egg_pacing_bands.sql')
    assert_latest_definition('fn_claim_warmup', '0018_egg_pacing_bands.sql')

    parts = [HEADER]

    parts.append("""-- ----------------------------------------------------------------------------
-- 9. fn_eggs_enforce_storage_cap — 加入判定で期限も見る（0010 版を機械抽出して置換）
-- ----------------------------------------------------------------------------
""")
    parts.append(build_storage_cap(src_0010))
    parts.append("""

-- トリガー（trg_eggs_enforce_storage_cap）は 0010 のまま（関数の中身だけ差し替え）。


-- ----------------------------------------------------------------------------
-- 10. fn_apply_growth — 枠番号つきの育成卵すべてに加点（0016 版を機械抽出して置換）
-- ----------------------------------------------------------------------------
""")
    parts.append(build_apply_growth(src_0016))
    parts.append("""

-- 内部専用（0002 / 0016 と同方針）。再掲。
revoke all on function public.fn_apply_growth(uuid, integer, date, text)
  from public, anon, authenticated;


-- ----------------------------------------------------------------------------
-- 11. fn_finalize_day — スタンプと「最初の3個」を足す（0018 版を機械抽出して置換）
-- ----------------------------------------------------------------------------
""")
    parts.append(build_finalize_day(src_0018))
    parts.append("""

-- ⚠️ 0012 / 0016 / 0018 の剥奪を必ず再掲する（本体を直接呼べると、0011 の日付境界ガードを
--    迂回して任意の過去日を確定できる）。
revoke execute on function public.fn_finalize_day(date)
  from public, anon, authenticated;


-- ----------------------------------------------------------------------------
-- 12. fn_claim_warmup — 最初の卵の置き場所 / 初回ボーナスは卵1個だけ
--     （0018 版を機械抽出して置換）
-- ----------------------------------------------------------------------------
""")
    parts.append(build_claim_warmup(src_0018))
    parts.append("""

-- クライアントが呼ぶ入口（0003 / 0018 と同じ）。再掲。
revoke all on function public.fn_claim_warmup(integer)
  from public, anon, authenticated;
grant execute on function public.fn_claim_warmup(integer) to authenticated;


-- ----------------------------------------------------------------------------
-- 13. fn_hatch_egg — メインの卵の自動切り替え / 「最初の3個」
--     （0005 版を機械抽出して置換）
-- ----------------------------------------------------------------------------
""")
    parts.append(build_hatch_egg(src_0005))
    parts.append("""

-- クライアントが呼ぶ入口（0002 / 0005 と同じ）。再掲。
revoke all on function public.fn_hatch_egg(uuid)
  from public, anon, authenticated;
grant execute on function public.fn_hatch_egg(uuid) to authenticated;


-- ----------------------------------------------------------------------------
-- 14. fn_ensure_first_egg — 「最初の3個」を先に試す（0009 版を機械抽出して置換）
-- ----------------------------------------------------------------------------
""")
    parts.append(build_ensure_first_egg(src_0009))
    parts.append("""

-- クライアントが呼ぶ入口（0009 と同じ）。再掲。
revoke all on function public.fn_ensure_first_egg()
  from public, anon, authenticated;
grant execute on function public.fn_ensure_first_egg() to authenticated;


""")
    parts.append(PUBLIC_RPCS)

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
