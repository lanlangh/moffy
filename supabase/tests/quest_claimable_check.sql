-- ============================================================================
-- quest_claimable_check.sql — 0019（クエストを受け取れるようにする）の動作検証
-- ----------------------------------------------------------------------------
-- 前提: local_auth_stub.sql → 0001〜0019 を適用した **テスト用 DB**（CI の postgres サービス）。
--       本番には流さない（テストユーザーを作り、台帳・卵・クエストを書く）。
-- 合否: 期待と違えば raise exception で落ちる（CI ゲート）。
--
-- 検証する仕様（docs/design/EGG_ECONOMY_DESIGN.md §1-2 / §5 Step 0）:
--   1. 定義 … 今週300pt / 今週1個孵そう / 文言。id と報酬は不変
--   2. 循環の解消 … 同期しただけで is_completed と進捗が立つ → 受け取れる → 二重には受け取れない
--   3. 連続日数 … 受取では増えない（確定だけが動かす）
--   4. 未達 … △ / 計測なし / 未提出 は達成にならず、受取は拒否される
--   5. デイリーの対応 … 利用日 U を数えるのは period U+1 だけ（前日の行では達成にならない）
--   6. 週の窓 … 前の日曜〜土曜ぶんを数える。隣の週と重ならない
--   7. 報酬卵の置き場所 … 空き育成枠 → 保管庫 → どちらも満杯なら失敗（報酬は消費しない）
--   8. 孵化の数
--   9. 評価の失敗が同期を落とさない
--  10. 進捗の値と達成判定が食い違わない
--  11. 内部関数はクライアントから呼べない
--  12. 受取期限 … 今期と1つ前の期間だけ。それより古い行は条件を満たしていても受け取れない
--  13. 日本以外のタイムゾーンでも、期間・確定・受取期限がそろう
-- ============================================================================

\set ON_ERROR_STOP on
\echo '================ quest_claimable_check.sql 開始 ================'

-- ----------------------------------------------------------------------------
-- 共通ヘルパ（テストだけで使う / 本番に無い）
-- ----------------------------------------------------------------------------
create or replace function pg_temp.t_user(p_id uuid)
returns void language plpgsql as $$
begin
  insert into auth.users(id) values (p_id) on conflict (id) do nothing;
  insert into public.profiles(id) values (p_id) on conflict (id) do nothing;
  perform set_config('request.jwt.claim.sub', p_id::text, false);
end $$;

-- サーバー当日（Asia/Tokyo）。fn_sync_quests のデイリー period と同じ式。
create or replace function pg_temp.t_today()
returns date language sql stable as $$
  select (now() at time zone 'Asia/Tokyo')::date
$$;

-- 提出・確定できる唯一の日（前日）。
create or replace function pg_temp.t_target()
returns date language sql stable as $$
  select pg_temp.t_today() - 1
$$;

-- 今週の月曜（fn_sync_quests の週 period と同じ式）。
create or replace function pg_temp.t_week()
returns date language sql stable as $$
  select date_trunc('week', pg_temp.t_today())::date
$$;

-- 当期のクエスト行（同期済みであること）。
create or replace function pg_temp.t_quest(p_uid uuid, p_quest text)
returns public.user_quests language sql stable as $$
  select uq.*
    from public.user_quests uq
   where uq.user_id = p_uid and uq.quest_id = p_quest
     and uq.period_start = case
           when uq.kind = 'weekly' then pg_temp.t_week() else pg_temp.t_today() end
$$;

-- 削減ptの台帳を直接作る（週の窓を確かめるため。確定は前日ぶんしか通らないので）。
create or replace function pg_temp.t_ledger(p_uid uuid, p_date date, p_amount integer)
returns void language plpgsql as $$
begin
  insert into public.point_ledger(user_id, ledger_date, source, amount, idempotency_key)
  values (p_uid, p_date, 'reduction', p_amount,
          p_uid::text || ':' || p_date::text || ':reduction');
end $$;

-- 卵を直接作る（枠・保管庫を埋めるため）。
create or replace function pg_temp.t_egg(
  p_uid uuid, p_location public.egg_location, p_slot integer, p_active boolean,
  p_growth integer default 0)
returns uuid language plpgsql as $$
declare v_id uuid;
begin
  insert into public.eggs(
    user_id, rarity, growth_points, location, slot_index, is_active, acquired_source)
  values (p_uid, 'normal', p_growth, p_location, p_slot, p_active, 'starter')
  returning id into v_id;
  return v_id;
end $$;

-- ----------------------------------------------------------------------------
-- 1. 定義: 達成できる目標と文言。id と報酬は不変
-- ----------------------------------------------------------------------------
do $$
declare
  d public.quest_definitions;
begin
  select * into d from public.quest_definitions where id = 'weekly_points_1000';
  if d.title <> '今週300pt' or d.condition is distinct from '{"type":"points_earn","target":300}'::jsonb then
    raise exception '[FAIL] weekly_points_1000 が 今週300pt になっていない: % / %', d.title, d.condition;
  end if;
  if d.reward ->> 'egg_rarity' <> 'rare' or (d.reward ->> 'gems')::integer <> 20 then
    raise exception '[FAIL] weekly_points_1000 の報酬が変わっている: %', d.reward;
  end if;

  select * into d from public.quest_definitions where id = 'weekly_hatch_3';
  if d.title <> '今週1個孵そう' or d.condition is distinct from '{"type":"hatch_count","target":1}'::jsonb then
    raise exception '[FAIL] weekly_hatch_3 が 今週1個孵そう になっていない: % / %', d.title, d.condition;
  end if;
  if (d.reward ->> 'points')::integer <> 100 or (d.reward ->> 'gems')::integer <> 10 then
    raise exception '[FAIL] weekly_hatch_3 の報酬が変わっている: %', d.reward;
  end if;

  select * into d from public.quest_definitions where id = 'daily_reduce_30';
  if d.title <> 'ふだんより30分少なく'
     or d.condition is distinct from '{"type":"reduce_total","target":30}'::jsonb
     or (d.reward ->> 'points')::integer <> 50 then
    raise exception '[FAIL] daily_reduce_30 の文言/条件/報酬が想定と違う: % / % / %', d.title, d.condition, d.reward;
  end if;

  select * into d from public.quest_definitions where id = 'daily_streak_keep';
  if d.title <> '連続をキープ'
     or d.condition is distinct from '{"type":"streak_keep","target":1}'::jsonb
     or (d.reward ->> 'points')::integer <> 20 then
    raise exception '[FAIL] daily_streak_keep の文言/条件/報酬が想定と違う: % / % / %', d.title, d.condition, d.reward;
  end if;

  -- 有効な定義は4つのまま（アプリの見本データ kMockQuestIds と一致させている）。
  if (select array_agg(id order by id) from public.quest_definitions where is_active)
     is distinct from array['daily_reduce_30','daily_streak_keep','weekly_hatch_3','weekly_points_1000'] then
    raise exception '[FAIL] 有効なクエスト定義が4つでない';
  end if;
  raise notice '=== 1. 定義（目標・文言・報酬は不変）PASS ===';
end $$;

-- ----------------------------------------------------------------------------
-- 2. 循環の解消: 同期しただけで達成と進捗が立つ → 受け取れる → 二重には受け取れない
-- 3. 連続日数: 受取では増えない
-- ----------------------------------------------------------------------------
do $$
declare
  u uuid := '00000000-0000-0000-0000-00000000b001';
  r jsonb;
  q public.user_quests;
  v_pts integer;
  v_streak integer;
  v_last date;
begin
  perform pg_temp.t_user(u);
  perform public.fn_set_usual_minutes(120);

  -- 結果がまだ無い状態で同期しても、何も達成にならず、落ちない。
  r := public.fn_sync_quests();
  if (r ->> 'synced')::boolean is not true
     or (r ->> 'daily_period')::date <> pg_temp.t_today()
     or (r ->> 'weekly_period')::date <> pg_temp.t_week() then
    raise exception '[FAIL] fn_sync_quests の戻りが想定と違う: %', r;
  end if;
  if exists (select 1 from public.user_quests where user_id = u and is_completed) then
    raise exception '[FAIL] 結果が無いのに達成になっている';
  end if;
  q := pg_temp.t_quest(u, 'daily_reduce_30');
  if q.id is null or q.progress is distinct from '{"value":0}'::jsonb then
    raise exception '[FAIL] 結果が無いときの進捗は 0 のはず: %', q.progress;
  end if;

  -- 昨日 = 50分（R=120 → ◎100pt、減らせた分 70分、連続 1）。
  r := public.fn_submit_and_finalize_day(pg_temp.t_target(), 50, '{"com.x":50}'::jsonb, 'exact-minutes', true);
  if r ->> 'band' <> 'great' then
    raise exception '[FAIL] 前提: ◎ になっていない: %', r;
  end if;

  -- 同期しただけで（受取処理を呼ばずに）達成と進捗が立つ。
  perform public.fn_sync_quests();
  q := pg_temp.t_quest(u, 'daily_reduce_30');
  if q.is_completed is not true or q.completed_at is null
     or q.progress is distinct from '{"value":70}'::jsonb or q.reward_granted then
    raise exception '[FAIL] ふだんより30分少なく: 同期で達成・進捗70 になっていない: % / % / %',
      q.is_completed, q.progress, q.reward_granted;
  end if;
  q := pg_temp.t_quest(u, 'daily_streak_keep');
  if q.is_completed is not true or q.progress is distinct from '{"value":1}'::jsonb then
    raise exception '[FAIL] 連続をキープ: 同期で達成になっていない: % / %', q.is_completed, q.progress;
  end if;
  q := pg_temp.t_quest(u, 'weekly_points_1000');
  if q.is_completed or q.progress is distinct from '{"value":100}'::jsonb then
    raise exception '[FAIL] 今週300pt: 100pt の時点で未達・進捗100 のはず: % / %', q.is_completed, q.progress;
  end if;
  q := pg_temp.t_quest(u, 'weekly_hatch_3');
  if q.is_completed or q.progress is distinct from '{"value":0}'::jsonb then
    raise exception '[FAIL] 今週1個孵そう: 孵化 0 で未達のはず: % / %', q.is_completed, q.progress;
  end if;

  -- 受け取る（アプリと同じ順: fn_evaluate_quest → fn_grant_quest_reward）。
  q := pg_temp.t_quest(u, 'daily_reduce_30');
  perform public.fn_evaluate_quest(q.id);
  r := public.fn_grant_quest_reward(q.id);
  if (r ->> 'granted')::boolean is not true or (r ->> 'points')::integer <> 50 then
    raise exception '[FAIL] 受取に失敗: %', r;
  end if;
  select point_balance into v_pts from public.profiles where id = u;
  if v_pts <> 150 then
    raise exception '[FAIL] 残高は 100（確定）+ 50（報酬）= 150 のはず: %', v_pts;
  end if;

  -- 3. 連続日数は受取で動かない（確定の 1 のまま・日付も昨日のまま）。
  select current_streak, last_progress_date into v_streak, v_last
    from public.streaks where user_id = u;
  if v_streak <> 1 or v_last <> pg_temp.t_target() then
    raise exception '[FAIL] 受取で連続日数が動いた: % / %', v_streak, v_last;
  end if;

  -- 二重には受け取れない（冪等）。
  r := public.fn_grant_quest_reward(q.id);
  if (r ->> 'granted')::boolean is not false or r ->> 'reason' <> 'already_granted' then
    raise exception '[FAIL] 二重受取が通った: %', r;
  end if;
  select point_balance into v_pts from public.profiles where id = u;
  if v_pts <> 150 then
    raise exception '[FAIL] 二重受取で残高が増えた: %', v_pts;
  end if;

  -- もう一度同期しても、達成・受取済みは変わらない。
  perform public.fn_sync_quests();
  q := pg_temp.t_quest(u, 'daily_reduce_30');
  if q.is_completed is not true or q.reward_granted is not true then
    raise exception '[FAIL] 再同期で達成/受取済みが外れた';
  end if;

  -- もう一方のデイリーも受け取れる。連続日数はやはり 1 のまま。
  q := pg_temp.t_quest(u, 'daily_streak_keep');
  r := public.fn_grant_quest_reward(q.id);
  if (r ->> 'granted')::boolean is not true or (r ->> 'points')::integer <> 20 then
    raise exception '[FAIL] 連続をキープ の受取に失敗: %', r;
  end if;
  select current_streak into v_streak from public.streaks where user_id = u;
  if v_streak <> 1 then
    raise exception '[FAIL] デイリーを2つ受け取ったら連続日数が増えた: %', v_streak;
  end if;

  -- 達成は取り消さない: あとから条件が偽になっても（ここでは連続日数を 0 に書き換える）、
  -- 再同期で is_completed は true のまま。
  update public.streaks set current_streak = 0 where user_id = u;
  perform public.fn_sync_quests();
  q := pg_temp.t_quest(u, 'daily_streak_keep');
  if q.is_completed is not true or q.reward_granted is not true then
    raise exception '[FAIL] 条件が偽になったら達成/受取済みが外れた: % / %', q.is_completed, q.reward_granted;
  end if;
  raise notice '=== 2-3. 同期で達成→受取→二重不可 / 連続日数は受取で動かない / 達成は取り消さない PASS ===';
end $$;

-- ----------------------------------------------------------------------------
-- 4. 未達: △ / 計測なし は達成にならず、受取は拒否される
-- ----------------------------------------------------------------------------
do $$
declare
  u_poor uuid := '00000000-0000-0000-0000-00000000b011';
  u_unm  uuid := '00000000-0000-0000-0000-00000000b012';
  q public.user_quests;
  v_rejected boolean;
begin
  -- △: 120分（R=120 → 減らせた分 0・連続 0）
  perform pg_temp.t_user(u_poor);
  perform public.fn_set_usual_minutes(120);
  perform public.fn_submit_and_finalize_day(pg_temp.t_target(), 120, '{"com.x":120}'::jsonb, 'exact-minutes', true);
  perform public.fn_sync_quests();
  if exists (select 1 from public.user_quests where user_id = u_poor and kind = 'daily' and is_completed) then
    raise exception '[FAIL] △ の日にデイリーが達成になった';
  end if;
  q := pg_temp.t_quest(u_poor, 'daily_reduce_30');
  if q.progress is distinct from '{"value":0}'::jsonb then
    raise exception '[FAIL] △ の日の進捗は 0 のはず: %', q.progress;
  end if;
  v_rejected := false;
  begin
    perform public.fn_grant_quest_reward(q.id);
  exception when others then
    if sqlerrm like '%quest_not_completed%' then v_rejected := true; else raise; end if;
  end;
  if not v_rejected then
    raise exception '[FAIL] 未達のクエストを受け取れた';
  end if;
  -- 週の pt は △ の 15pt が進捗に出る（達成はしない）。
  q := pg_temp.t_quest(u_poor, 'weekly_points_1000');
  if q.is_completed or q.progress is distinct from '{"value":15}'::jsonb then
    raise exception '[FAIL] 今週300pt: △ の 15pt が進捗に出ていない: % / %', q.is_completed, q.progress;
  end if;

  -- 計測なし: 0分だが is_measured=false → 0pt・達成にならない
  perform pg_temp.t_user(u_unm);
  perform public.fn_set_usual_minutes(120);
  perform public.fn_submit_and_finalize_day(pg_temp.t_target(), 0, '{}'::jsonb, 'threshold-achievement', false);
  perform public.fn_sync_quests();
  if exists (select 1 from public.user_quests where user_id = u_unm and is_completed) then
    raise exception '[FAIL] 計測なしの日にクエストが達成になった';
  end if;
  q := pg_temp.t_quest(u_unm, 'daily_reduce_30');
  if q.progress is distinct from '{"value":0}'::jsonb then
    raise exception '[FAIL] 計測なしの日の進捗は 0 のはず: %', q.progress;
  end if;
  raise notice '=== 4. △ / 計測なし は未達・受取拒否 PASS ===';
end $$;

-- ----------------------------------------------------------------------------
-- 5. デイリーの対応: 利用日 U を数えるのは period U+1 だけ
--    10. 進捗の値と達成判定が食い違わない（reduce_total）
-- ----------------------------------------------------------------------------
do $$
declare
  u uuid := '00000000-0000-0000-0000-00000000b021';
  c_reduce jsonb := '{"type":"reduce_total","target":30}'::jsonb;
  c_streak jsonb := '{"type":"streak_keep","target":1}'::jsonb;
  v integer;
begin
  perform pg_temp.t_user(u);
  perform public.fn_set_usual_minutes(120);
  perform public.fn_submit_and_finalize_day(pg_temp.t_target(), 60, '{"com.x":60}'::jsonb, 'exact-minutes', true);

  -- きょうの period（= 利用日 + 1）では達成。
  if not public.quest_condition_met(u, c_reduce, 'daily', pg_temp.t_today())
     or not public.quest_condition_met(u, c_streak, 'daily', pg_temp.t_today()) then
    raise exception '[FAIL] きょうの period で、昨日の結果が達成にならない';
  end if;
  -- 昨日の period（= 利用日そのもの）では達成にならない（0018 までの引き方。二重達成の防止）。
  if public.quest_condition_met(u, c_reduce, 'daily', pg_temp.t_target())
     or public.quest_condition_met(u, c_streak, 'daily', pg_temp.t_target()) then
    raise exception '[FAIL] 昨日の period でも達成になる（同じ結果で二重に達成できる）';
  end if;
  -- あしたの period でも達成にならない（あしたは、きょうの結果を待つ）。
  if public.quest_condition_met(u, c_reduce, 'daily', pg_temp.t_today() + 1)
     or public.quest_condition_met(u, c_streak, 'daily', pg_temp.t_today() + 1) then
    raise exception '[FAIL] あしたの period でも達成になる';
  end if;

  -- 進捗の値と達成判定が食い違わない: 値 = 60、達成 ⇔ 値 >= target。
  v := public.quest_progress_value(u, c_reduce, 'daily', pg_temp.t_today());
  if v <> 60 then
    raise exception '[FAIL] 減らせた分は 120 - 60 = 60 のはず: %', v;
  end if;
  if public.quest_condition_met(u, '{"type":"reduce_total","target":60}'::jsonb, 'daily', pg_temp.t_today()) is not true
     or public.quest_condition_met(u, '{"type":"reduce_total","target":61}'::jsonb, 'daily', pg_temp.t_today()) is not false then
    raise exception '[FAIL] 進捗 60 と達成判定（target 60 / 61）が食い違う';
  end if;
  if public.quest_progress_value(u, c_reduce, 'daily', pg_temp.t_target()) <> 0 then
    raise exception '[FAIL] 昨日の period の進捗は 0 のはず';
  end if;
  raise notice '=== 5/10. 利用日 U は period U+1 だけ / 進捗と達成が一致 PASS ===';
end $$;

-- ----------------------------------------------------------------------------
-- 6. 週の窓: 前の日曜〜土曜ぶんを数える。隣の週と重ならない
-- 7a. 報酬卵: 卵が1個も無ければ、育成枠1・アクティブで届く
-- ----------------------------------------------------------------------------
do $$
declare
  u uuid := '00000000-0000-0000-0000-00000000b031';
  w date := pg_temp.t_week();
  c jsonb := '{"type":"points_earn","target":300}'::jsonb;
  q public.user_quests;
  r jsonb;
  e public.eggs;
  v integer;
begin
  perform pg_temp.t_user(u);
  perform pg_temp.t_ledger(u, w - 2, 100);  -- 前の土曜: 先週ぶん（数えない）
  perform pg_temp.t_ledger(u, w - 1, 100);  -- 前の日曜: 月曜に届く（数える）
  perform pg_temp.t_ledger(u, w,     100);  -- 月曜（数える）
  perform pg_temp.t_ledger(u, w + 5, 100);  -- 土曜: 日曜に届く（数える）
  perform pg_temp.t_ledger(u, w + 6, 100);  -- 日曜: 来週の月曜に届く（数えない）

  v := public.quest_progress_value(u, c, 'weekly', w);
  if v <> 300 then
    raise exception '[FAIL] 今週の窓（前の日曜〜土曜）の合計は 300 のはず: %', v;
  end if;
  if not public.quest_condition_met(u, c, 'weekly', w) then
    raise exception '[FAIL] 300pt で 今週300pt が達成にならない';
  end if;
  if public.quest_condition_met(u, '{"type":"points_earn","target":301}'::jsonb, 'weekly', w) then
    raise exception '[FAIL] 300pt で target 301 が達成になる（窓が広すぎる）';
  end if;
  -- 隣の週と重ならない: 先週は前の土曜だけ、来週はこの日曜だけ。
  if public.quest_progress_value(u, c, 'weekly', w - 7) <> 100
     or public.quest_progress_value(u, c, 'weekly', w + 7) <> 100 then
    raise exception '[FAIL] 隣の週の窓が想定と違う（同じ結果を二重に数えている）: % / %',
      public.quest_progress_value(u, c, 'weekly', w - 7),
      public.quest_progress_value(u, c, 'weekly', w + 7);
  end if;

  -- 同期 → 達成 → 受取: レアの卵 + ジェム20。卵が無いので育成枠1・アクティブで届く。
  perform public.fn_sync_quests();
  q := pg_temp.t_quest(u, 'weekly_points_1000');
  if q.is_completed is not true or q.progress is distinct from '{"value":300}'::jsonb then
    raise exception '[FAIL] 今週300pt: 同期で達成になっていない: % / %', q.is_completed, q.progress;
  end if;
  r := public.fn_grant_quest_reward(q.id);
  if (r ->> 'granted')::boolean is not true or r ->> 'egg_rarity' <> 'rare' or (r ->> 'gems')::integer <> 20 then
    raise exception '[FAIL] 今週300pt の受取に失敗: %', r;
  end if;
  if (select gem_balance from public.profiles where id = u) <> 20 then
    raise exception '[FAIL] ジェムが 20 入っていない';
  end if;
  if (select count(*) from public.eggs where user_id = u) <> 1 then
    raise exception '[FAIL] 卵が1個だけ届くはず';
  end if;
  select * into e from public.eggs where user_id = u;
  if e.rarity <> 'rare' or e.location <> 'incubating' or e.slot_index <> 1
     or e.is_active is not true or e.acquired_source <> 'quest' or e.growth_points <> 0 then
    raise exception '[FAIL] 報酬卵は レア・育成枠1・アクティブ・quest のはず: % % % % %',
      e.rarity, e.location, e.slot_index, e.is_active, e.acquired_source;
  end if;
  raise notice '=== 6/7a. 週の窓（隣と重ならない）/ 報酬卵が空の枠へ届く PASS ===';
end $$;

-- ----------------------------------------------------------------------------
-- 7b. 報酬卵: 空いている枠の小さい番号へ。アクティブは変えない。
--     枠番号なしの「育成中」は枠を占めない
-- ----------------------------------------------------------------------------
do $$
declare
  u uuid := '00000000-0000-0000-0000-00000000b041';
  v_active uuid;
  v_new uuid;
  e public.eggs;
begin
  perform pg_temp.t_user(u);
  perform pg_temp.t_egg(u, 'incubating', 1, false);
  v_active := pg_temp.t_egg(u, 'incubating', 3, true);
  -- 枠番号なしの育成中（アプリの直接更新でしか作れない不整合）。枠 2 を塞がない。
  perform pg_temp.t_egg(u, 'incubating', null, false);

  v_new := public.fn_place_new_egg(u, 'rare', 'quest', 0);
  select * into e from public.eggs where id = v_new;
  if e.location <> 'incubating' or e.slot_index <> 2 or e.is_active then
    raise exception '[FAIL] 空いている枠 2 へ・非アクティブで入るはず: % % %', e.location, e.slot_index, e.is_active;
  end if;
  if (select id from public.eggs where user_id = u and is_active) <> v_active then
    raise exception '[FAIL] 既存のアクティブ卵が変わった';
  end if;

  -- 3枠とも埋まった → 次は保管庫へ（非アクティブ・枠番号なし）。
  v_new := public.fn_place_new_egg(u, 'normal', 'quest', 0);
  select * into e from public.eggs where id = v_new;
  if e.location <> 'storage' or e.slot_index is not null or e.is_active then
    raise exception '[FAIL] 枠が埋まっていれば保管庫へ入るはず: % % %', e.location, e.slot_index, e.is_active;
  end if;

  -- 育った状態で届ける指定（本体 0020 のプレミアムたまご用）が効く。負は 0 に丸める。
  v_new := public.fn_place_new_egg(u, 'epic', 'premium', 300);
  if (select growth_points from public.eggs where id = v_new) <> 300 then
    raise exception '[FAIL] p_growth が入っていない';
  end if;
  v_new := public.fn_place_new_egg(u, 'epic', 'premium', -5);
  if (select growth_points from public.eggs where id = v_new) <> 0 then
    raise exception '[FAIL] 負の p_growth が 0 に丸められていない';
  end if;
  raise notice '=== 7b. 空き枠の小さい番号へ / アクティブは不変 / 埋まれば保管庫 PASS ===';
end $$;

-- ----------------------------------------------------------------------------
-- 7c. 報酬卵: 育成枠も保管庫も満杯なら受取は失敗し、報酬は消費しない。
--     空ければ同じ受取ができる
-- ----------------------------------------------------------------------------
do $$
declare
  u uuid := '00000000-0000-0000-0000-00000000b051';
  w date := pg_temp.t_week();
  q public.user_quests;
  r jsonb;
  v_failed boolean := false;
  i integer;
begin
  perform pg_temp.t_user(u);
  perform pg_temp.t_egg(u, 'incubating', 1, true);
  perform pg_temp.t_egg(u, 'incubating', 2, false);
  perform pg_temp.t_egg(u, 'incubating', 3, false);
  for i in 1..20 loop
    perform pg_temp.t_egg(u, 'storage', null, false);
  end loop;
  if (select count(*) from public.eggs where user_id = u and location = 'storage') <> 20 then
    raise exception '[FAIL] 前提: 保管庫を 20 個にできていない';
  end if;
  -- 満杯のとき、置き場所を決める関数は null を返す（卵は増えない）。
  if public.fn_place_new_egg(u, 'rare', 'quest', 0) is not null then
    raise exception '[FAIL] 満杯なのに卵を置けた';
  end if;

  perform pg_temp.t_ledger(u, w - 1, 100);
  perform pg_temp.t_ledger(u, w,     100);
  perform pg_temp.t_ledger(u, w + 1, 100);
  perform public.fn_sync_quests();
  q := pg_temp.t_quest(u, 'weekly_points_1000');
  if q.is_completed is not true then
    raise exception '[FAIL] 前提: 今週300pt が達成になっていない';
  end if;

  begin
    perform public.fn_grant_quest_reward(q.id);
  exception when others then
    if sqlerrm like '%storage_full%' then v_failed := true; else raise; end if;
  end;
  if not v_failed then
    raise exception '[FAIL] 満杯なのに受取が成功した（卵が黙って消える）';
  end if;
  -- 報酬は消費されていない: 受取済みになっていない・ジェムも入っていない・卵も増えていない。
  q := pg_temp.t_quest(u, 'weekly_points_1000');
  if q.reward_granted then
    raise exception '[FAIL] 失敗したのに受取済みになっている';
  end if;
  if (select gem_balance from public.profiles where id = u) <> 0 then
    raise exception '[FAIL] 失敗したのにジェムが入っている';
  end if;
  if (select count(*) from public.eggs where user_id = u) <> 23 then
    raise exception '[FAIL] 失敗したのに卵の数が変わっている';
  end if;

  -- 保管庫を1つ空ければ、同じ受取ができる。
  delete from public.eggs
   where id = (select id from public.eggs where user_id = u and location = 'storage' limit 1);
  r := public.fn_grant_quest_reward(q.id);
  if (r ->> 'granted')::boolean is not true then
    raise exception '[FAIL] 空けたあとの受取に失敗: %', r;
  end if;
  if (select gem_balance from public.profiles where id = u) <> 20
     or (select count(*) from public.eggs where user_id = u and location = 'storage' and rarity = 'rare') <> 1 then
    raise exception '[FAIL] 空けたあとの受取で、ジェム20 と レアの卵（保管庫）が入っていない';
  end if;
  raise notice '=== 7c. 満杯なら失敗・報酬は消費しない / 空ければ受け取れる PASS ===';
end $$;

-- ----------------------------------------------------------------------------
-- 8. 孵化の数: 今週1個孵そう
-- ----------------------------------------------------------------------------
do $$
declare
  u uuid := '00000000-0000-0000-0000-00000000b061';
  v_egg uuid;
  q public.user_quests;
  r jsonb;
begin
  perform pg_temp.t_user(u);
  v_egg := pg_temp.t_egg(u, 'incubating', 1, true, 500);
  perform public.fn_sync_quests();
  q := pg_temp.t_quest(u, 'weekly_hatch_3');
  if q.is_completed then
    raise exception '[FAIL] 孵化前に 今週1個孵そう が達成になっている';
  end if;

  perform public.fn_hatch_egg(v_egg);
  perform public.fn_sync_quests();
  q := pg_temp.t_quest(u, 'weekly_hatch_3');
  if q.is_completed is not true or q.progress is distinct from '{"value":1}'::jsonb then
    raise exception '[FAIL] 1個孵化して 今週1個孵そう が達成にならない: % / %', q.is_completed, q.progress;
  end if;
  r := public.fn_grant_quest_reward(q.id);
  if (r ->> 'granted')::boolean is not true or (r ->> 'points')::integer <> 100 or (r ->> 'gems')::integer <> 10 then
    raise exception '[FAIL] 今週1個孵そう の受取に失敗: %', r;
  end if;
  raise notice '=== 8. 孵化の数（今週1個孵そう）PASS ===';
end $$;

-- ----------------------------------------------------------------------------
-- 9. 評価の失敗が同期を落とさない（クエスト画面とホームを止めない）
-- ----------------------------------------------------------------------------
do $$
declare
  u uuid := '00000000-0000-0000-0000-00000000b071';
  r jsonb;
  q public.user_quests;
begin
  perform pg_temp.t_user(u);
  perform public.fn_set_usual_minutes(120);
  perform public.fn_submit_and_finalize_day(pg_temp.t_target(), 50, '{"com.x":50}'::jsonb, 'exact-minutes', true);

  -- target が整数でない定義（評価が例外になる）を一時的に足す。
  insert into public.quest_definitions(id, kind, title, description, condition, reward, is_active)
  values ('t_broken', 'daily', 'broken', null,
          '{"type":"points_earn","target":"abc"}'::jsonb,
          '{"points":1,"gems":0,"egg_rarity":null}'::jsonb, true);

  r := public.fn_sync_quests();
  if (r ->> 'synced')::boolean is not true then
    raise exception '[FAIL] 壊れた定義があると同期が失敗する: %', r;
  end if;
  -- 壊れた定義は未達のまま、ほかのクエストはふつうに評価されている。
  if (select is_completed from public.user_quests where user_id = u and quest_id = 't_broken') then
    raise exception '[FAIL] 壊れた定義が達成になっている';
  end if;
  q := pg_temp.t_quest(u, 'daily_reduce_30');
  if q.is_completed is not true then
    raise exception '[FAIL] 壊れた定義のせいで、ほかのクエストが評価されていない';
  end if;

  delete from public.user_quests where quest_id = 't_broken';
  delete from public.quest_definitions where id = 't_broken';
  raise notice '=== 9. 評価の失敗が同期を落とさない PASS ===';
end $$;

-- ----------------------------------------------------------------------------
-- 12. 受取期限: 今期と1つ前の期間だけ。それより古い行は、条件を満たしていても受け取れない
--     （目標を下げた瞬間に、過去の週の行がさかのぼって払えるようになるのを防ぐ）
-- ----------------------------------------------------------------------------
do $$
declare
  u uuid := '00000000-0000-0000-0000-00000000b081';
  w date := pg_temp.t_week();
  d date := pg_temp.t_today();
  c_points jsonb := '{"type":"points_earn","target":300}'::jsonb;
  c_reduce jsonb := '{"type":"reduce_total","target":30}'::jsonb;
  v_old_week uuid;
  v_last_week uuid;
  v_old_day uuid;
  v_yesterday uuid;
  r jsonb;
  v_expired boolean;
begin
  perform pg_temp.t_user(u);

  -- 2週前と先週の週クエスト行（過去に同期されて残っている行を再現する）。どちらも 300pt。
  insert into public.user_quests(user_id, quest_id, kind, period_start)
  values (u, 'weekly_points_1000', 'weekly', w - 14) returning id into v_old_week;
  insert into public.user_quests(user_id, quest_id, kind, period_start)
  values (u, 'weekly_points_1000', 'weekly', w - 7) returning id into v_last_week;
  perform pg_temp.t_ledger(u, w - 15, 100);
  perform pg_temp.t_ledger(u, w - 14, 100);
  perform pg_temp.t_ledger(u, w - 13, 100);
  perform pg_temp.t_ledger(u, w - 8, 100);
  perform pg_temp.t_ledger(u, w - 7, 100);
  perform pg_temp.t_ledger(u, w - 6, 100);
  if not public.quest_condition_met(u, c_points, 'weekly', w - 14)
     or not public.quest_condition_met(u, c_points, 'weekly', w - 7) then
    raise exception '[FAIL] 前提: 過去2週とも 300pt の条件を満たしていない';
  end if;

  -- 2週前の行: 条件は満たしているが、期限切れ。
  v_expired := false;
  begin
    perform public.fn_grant_quest_reward(v_old_week);
  exception when others then
    if sqlerrm like '%quest_expired%' then v_expired := true; else raise; end if;
  end;
  if not v_expired then
    raise exception '[FAIL] 2週前の週クエストを受け取れた（過去の週がさかのぼって払える）';
  end if;
  if (select reward_granted from public.user_quests where id = v_old_week)
     or (select count(*) from public.eggs where user_id = u) <> 0
     or (select gem_balance from public.profiles where id = u) <> 0 then
    raise exception '[FAIL] 期限切れなのに報酬が動いた';
  end if;

  -- 先週の行: 1つ前の期間なので受け取れる（週をまたいだ直後の受取を弾かない）。
  r := public.fn_grant_quest_reward(v_last_week);
  if (r ->> 'granted')::boolean is not true then
    raise exception '[FAIL] 先週の週クエスト（猶予の範囲）を受け取れない: %', r;
  end if;

  -- デイリー: おととい period の行（利用日 = 3日前）は期限切れ。きのう period の行は受け取れる。
  insert into public.usage_daily(
    user_id, usage_date, total_minutes, per_app_minutes, source_mode,
    is_finalized, is_anomaly, is_measured)
  values (u, d - 3, 50, '{}'::jsonb, 'exact-minutes', true, false, true),
         (u, d - 2, 50, '{}'::jsonb, 'exact-minutes', true, false, true);
  insert into public.baselines(
    user_id, baseline_date, raw_average_minutes, applied_minutes, sample_days, stage)
  values (u, d - 3, null, 120, 0, 'confirmed'),
         (u, d - 2, null, 120, 0, 'confirmed');
  insert into public.user_quests(user_id, quest_id, kind, period_start)
  values (u, 'daily_reduce_30', 'daily', d - 2) returning id into v_old_day;
  insert into public.user_quests(user_id, quest_id, kind, period_start)
  values (u, 'daily_reduce_30', 'daily', d - 1) returning id into v_yesterday;
  if not public.quest_condition_met(u, c_reduce, 'daily', d - 2)
     or not public.quest_condition_met(u, c_reduce, 'daily', d - 1) then
    raise exception '[FAIL] 前提: 過去2日ぶんのデイリーが条件を満たしていない';
  end if;

  v_expired := false;
  begin
    perform public.fn_grant_quest_reward(v_old_day);
  exception when others then
    if sqlerrm like '%quest_expired%' then v_expired := true; else raise; end if;
  end;
  if not v_expired then
    raise exception '[FAIL] おとといのデイリーを受け取れた';
  end if;
  r := public.fn_grant_quest_reward(v_yesterday);
  if (r ->> 'granted')::boolean is not true or (r ->> 'points')::integer <> 50 then
    raise exception '[FAIL] きのうのデイリー（猶予の範囲）を受け取れない: %', r;
  end if;
  raise notice '=== 12. 受取期限（今期と1つ前だけ）PASS ===';
end $$;

-- ----------------------------------------------------------------------------
-- 13. 日本以外のタイムゾーン: 期間・確定・受取期限がすべて本人のタイムゾーンでそろう
-- ----------------------------------------------------------------------------
do $$
declare
  u uuid := '00000000-0000-0000-0000-00000000b091';
  v_today date := (now() at time zone 'UTC')::date;
  r jsonb;
  q public.user_quests;
begin
  perform pg_temp.t_user(u);
  update public.profiles set timezone = 'UTC' where id = u;
  perform public.fn_set_usual_minutes(120);

  r := public.fn_submit_and_finalize_day(v_today - 1, 50, '{"com.x":50}'::jsonb, 'exact-minutes', true);
  if (r ->> 'finalized')::boolean is not true or r ->> 'band' <> 'great' then
    raise exception '[FAIL] 前提: UTC のユーザーの前日が確定できていない: %', r;
  end if;
  r := public.fn_sync_quests();
  if (r ->> 'daily_period')::date <> v_today then
    raise exception '[FAIL] UTC のユーザーのデイリー period が本人の今日でない: %', r;
  end if;
  select * into q from public.user_quests
   where user_id = u and quest_id = 'daily_reduce_30' and period_start = v_today;
  if q.is_completed is not true or q.progress is distinct from '{"value":70}'::jsonb then
    raise exception '[FAIL] UTC のユーザーで、同期しても達成にならない: % / %', q.is_completed, q.progress;
  end if;
  r := public.fn_grant_quest_reward(q.id);
  if (r ->> 'granted')::boolean is not true then
    raise exception '[FAIL] UTC のユーザーが今期のデイリーを受け取れない: %', r;
  end if;
  raise notice '=== 13. 日本以外のタイムゾーン PASS ===';
end $$;

-- ----------------------------------------------------------------------------
-- 11. 内部関数はクライアントから呼べない / 入口は authenticated だけ
-- ----------------------------------------------------------------------------
do $$
begin
  if has_function_privilege('authenticated', 'public.fn_place_new_egg(uuid, public.egg_rarity, text, integer)', 'execute')
     or has_function_privilege('anon', 'public.fn_place_new_egg(uuid, public.egg_rarity, text, integer)', 'execute') then
    raise exception '[FAIL] fn_place_new_egg をクライアントが呼べる（卵を無限に作れる）';
  end if;
  if has_function_privilege('authenticated', 'public.quest_progress_value(uuid, jsonb, public.quest_kind, date)', 'execute')
     or has_function_privilege('anon', 'public.quest_progress_value(uuid, jsonb, public.quest_kind, date)', 'execute') then
    raise exception '[FAIL] quest_progress_value をクライアントが呼べる';
  end if;
  if has_function_privilege('authenticated', 'public.quest_condition_met(uuid, jsonb, public.quest_kind, date)', 'execute') then
    raise exception '[FAIL] quest_condition_met をクライアントが呼べる';
  end if;
  if not has_function_privilege('authenticated', 'public.fn_sync_quests()', 'execute')
     or has_function_privilege('anon', 'public.fn_sync_quests()', 'execute') then
    raise exception '[FAIL] fn_sync_quests の権限が authenticated=可 / anon=不可 でない';
  end if;
  if not has_function_privilege('authenticated', 'public.fn_grant_quest_reward(uuid)', 'execute')
     or has_function_privilege('anon', 'public.fn_grant_quest_reward(uuid)', 'execute') then
    raise exception '[FAIL] fn_grant_quest_reward の権限が authenticated=可 / anon=不可 でない';
  end if;
  raise notice '=== 11. 権限（内部関数は不可 / 入口は authenticated だけ）PASS ===';
end $$;

\echo '================ quest_claimable_check.sql 全項目 PASS ================'
