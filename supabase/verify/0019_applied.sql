-- ============================================================================
-- 0019_applied.sql — 0019（クエストを受け取れるようにする）が正しく当たっているかの検査
-- ----------------------------------------------------------------------------
-- **読むだけ**（SELECT と raise のみ。何も書かない）。本番にも流す。
--
-- 使われ方:
--   * .github/workflows/db-apply-0019.yml … 0019 を当てた**同じトランザクションの中**で流す。
--     ここが落ちれば適用ごとロールバックされる（COMMIT してから検査して「赤いのに
--     反映済み」になるのを避ける）。
--   * .github/workflows/db-sql-test.yml … CI の PostgreSQL に 0001〜 を当てたあとに流す
--     （この検査そのものが正しい DB で通ることを PR の段階で確かめる）。
--
-- 期待と違えば raise exception で落ちる。
-- ops.snap_0019_*（ロールバックの材料）は、適用ワークフローが作ったときだけ検査する
-- （CI には ops スキーマが無い）。
-- ============================================================================
do $$
declare
  v_fail int := 0;
  v_src  text;
  d      record;
begin
  -- ============ quest_condition_met（受け取った日基準） ============
  v_src := coalesce((select prosrc from pg_proc
                      where oid = to_regprocedure('public.quest_condition_met(uuid, jsonb, public.quest_kind, date)')), '');
  if v_src not like '%v_usage_lo%' or v_src like '%usage_date = p_period%'
     or v_src like '%last_progress_date = p_period%' then
    raise warning '[FAIL] quest_condition_met が「受け取った日」基準になっていない';
    v_fail := v_fail + 1;
  end if;
  if v_src not like '%v_measured is not true%' then
    raise warning '[FAIL] quest_condition_met から 0018 の is_measured 判定が消えた';
    v_fail := v_fail + 1;
  end if;
  if has_function_privilege('authenticated','public.quest_condition_met(uuid, jsonb, public.quest_kind, date)','execute') then
    raise warning '[FAIL] authenticated が quest_condition_met を直接実行できる';
    v_fail := v_fail + 1;
  end if;

  -- ============ fn_sync_quests（達成判定と進捗を書く） ============
  v_src := coalesce((select prosrc from pg_proc where oid = to_regprocedure('public.fn_sync_quests()')), '');
  if v_src not like '%quest_progress_value%' or v_src not like '%quest_condition_met%' then
    raise warning '[FAIL] fn_sync_quests が今期の評価をしていない（受取ボタンが出ないまま）';
    v_fail := v_fail + 1;
  end if;
  if not has_function_privilege('authenticated','public.fn_sync_quests()','execute')
     or has_function_privilege('anon','public.fn_sync_quests()','execute') then
    raise warning '[FAIL] fn_sync_quests の権限が authenticated=可 / anon=不可 でない（クエスト画面が死ぬ）';
    v_fail := v_fail + 1;
  end if;

  -- ============ fn_grant_quest_reward（卵の置き場所 / 連続日数 / 受取期限） ============
  v_src := coalesce((select prosrc from pg_proc where oid = to_regprocedure('public.fn_grant_quest_reward(uuid)')), '');
  if v_src not like '%fn_place_new_egg%' or v_src not like '%storage_full%' then
    raise warning '[FAIL] fn_grant_quest_reward が卵の置き場所を決めていない（満杯で卵が黙って消える）';
    v_fail := v_fail + 1;
  end if;
  if v_src like '%v_streak_cur%' or v_src like '%longest_streak%' then
    raise warning '[FAIL] fn_grant_quest_reward に「受取で連続日数を +1」が残っている';
    v_fail := v_fail + 1;
  end if;
  if v_src not like '%quest_expired%' then
    raise warning '[FAIL] fn_grant_quest_reward に受取期限が無い（過去の週の行まで受け取れる）';
    v_fail := v_fail + 1;
  end if;
  if v_src not like '%quest_not_completed%' or v_src not like '%already_granted%' then
    raise warning '[FAIL] fn_grant_quest_reward から 0005 の再判定 / 冪等が消えた';
    v_fail := v_fail + 1;
  end if;
  if not has_function_privilege('authenticated','public.fn_grant_quest_reward(uuid)','execute')
     or has_function_privilege('anon','public.fn_grant_quest_reward(uuid)','execute') then
    raise warning '[FAIL] fn_grant_quest_reward の権限が authenticated=可 / anon=不可 でない';
    v_fail := v_fail + 1;
  end if;

  -- ============ 内部ヘルパ（新設）: 存在し、クライアントから呼べない ============
  if to_regprocedure('public.fn_place_new_egg(uuid, public.egg_rarity, text, integer)') is null then
    raise warning '[FAIL] fn_place_new_egg が無い';
    v_fail := v_fail + 1;
  elsif has_function_privilege('authenticated','public.fn_place_new_egg(uuid, public.egg_rarity, text, integer)','execute')
     or has_function_privilege('anon','public.fn_place_new_egg(uuid, public.egg_rarity, text, integer)','execute') then
    raise warning '[FAIL] クライアントが fn_place_new_egg を実行できる（卵を無限に作れる）';
    v_fail := v_fail + 1;
  end if;
  if to_regprocedure('public.quest_progress_value(uuid, jsonb, public.quest_kind, date)') is null then
    raise warning '[FAIL] quest_progress_value が無い';
    v_fail := v_fail + 1;
  elsif has_function_privilege('authenticated','public.quest_progress_value(uuid, jsonb, public.quest_kind, date)','execute')
     or has_function_privilege('anon','public.quest_progress_value(uuid, jsonb, public.quest_kind, date)','execute') then
    raise warning '[FAIL] クライアントが quest_progress_value を実行できる';
    v_fail := v_fail + 1;
  end if;

  -- ============ 定義の値 ============
  select * into d from public.quest_definitions where id = 'weekly_points_1000';
  if d.condition is distinct from '{"type":"points_earn","target":300}'::jsonb or d.title is distinct from '今週300pt' then
    raise warning '[FAIL] weekly_points_1000 が 今週300pt になっていない: % / %', d.title, d.condition;
    v_fail := v_fail + 1;
  end if;
  select * into d from public.quest_definitions where id = 'weekly_hatch_3';
  if d.condition is distinct from '{"type":"hatch_count","target":1}'::jsonb or d.title is distinct from '今週1個孵そう' then
    raise warning '[FAIL] weekly_hatch_3 が 今週1個孵そう になっていない: % / %', d.title, d.condition;
    v_fail := v_fail + 1;
  end if;
  if (select title from public.quest_definitions where id = 'daily_reduce_30') is distinct from 'ふだんより30分少なく'
     or (select title from public.quest_definitions where id = 'daily_streak_keep') is distinct from '連続をキープ' then
    raise warning '[FAIL] デイリー2本の文言が更新されていない';
    v_fail := v_fail + 1;
  end if;

  -- ============ 戻すための材料（適用ワークフローが作ったときだけ） ============
  if to_regclass('ops.snap_0019_functions') is not null then
    if coalesce((select count(*) from ops.snap_0019_functions), 0) < 3 then
      raise warning '[FAIL] ops.snap_0019_functions に関数3本の定義が無い（ロールバックの材料が無い）';
      v_fail := v_fail + 1;
    end if;
    if to_regclass('ops.snap_0019_quest_definitions') is null
       or coalesce((select count(*) from ops.snap_0019_quest_definitions), 0) < 4 then
      raise warning '[FAIL] ops.snap_0019_quest_definitions に旧定義が無い';
      v_fail := v_fail + 1;
    end if;
  end if;

  if v_fail > 0 then
    raise exception '0019 の検査 失敗（% 件）', v_fail;
  end if;
  raise notice '=== 0019 の検査 PASS ===';
end $$;
