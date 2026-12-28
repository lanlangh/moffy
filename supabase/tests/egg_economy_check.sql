-- ============================================================================
-- egg_economy_check.sql — 0020（たまごの配り方とプレミアム）の動作検証
-- ----------------------------------------------------------------------------
-- 前提: local_auth_stub.sql → 0001〜0020 を適用した **テスト用 DB**（CI の postgres サービス）。
--       本番には流さない（テストユーザーを作り、台帳・卵・加入状態を書く）。
-- 合否: 期待と違えば raise exception で落ちる（CI ゲート）。
--
-- 検証する仕様（docs/design/EGG_ECONOMY_DESIGN.md §3・§4・§5 Step 1）:
--   0. 設定値（アプリの定数・課金画面の数字と同じであること）
--   1. 同時育成 … 枠番号つきの育成卵すべてに同じ pt。台帳は1行。枠番号なし・保管庫は育たない
--   2. 減らせた日スタンプ … ◎/○ で +1、3個で卵1個。置けなければ消費しない
--   3. 最初の3個 … 孵化したことのある人に、未孵化が3個になるまで1人1回
--   4. メインの卵が孵化したら、残りの枠番号つきの卵がメインになる
--   5. プレミアムたまご便 … 加入中だけ・72時間に1個・5個まで・はじめての1個は300pt・二重に出ない
--   6. ジェム交換 … 120ジェム。置けたときだけ引く
--   7. 加入判定 … is_premium かつ 期限が未来（保管上限）
--   8. 卵のレア度の抽選 … egg_drop_distribution の standard / premium を使う
--   9. 初回ボーナス … 空いている枠方式・卵1個だけに入る
--  10. premium_since の管理（数えるのは加入していた時間だけ / 入り直しは続きから）
--  11. 権限（内部関数・egg_grants・新しい列）
--  13. スタンプの手順の失敗（一時的な失敗は確定ごとやり直し / それ以外は確定を落とさない）
--  12. 既存 RPC の戻り値（公開中の 1.3.0 が読むキーが残っている）
--
-- 確かめられないこと: 同時実行（2つの接続から同時に受け取る）。CI は1接続なので、
--   直列化（プロフィール行のロック）と一意キーは「続けて2回呼んでも1回ぶん」までを見る。
--
-- 時刻について: do ブロックは1トランザクションなので、ブロックの中の now() は動かない。
--   「72時間前に加入」などは now() からの差で作り、結果も now() からの差で確かめる。
-- ============================================================================

\set ON_ERROR_STOP on
\echo '================ egg_economy_check.sql 開始 ================'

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

create or replace function pg_temp.t_today()
returns date language sql stable as $$
  select (now() at time zone 'Asia/Tokyo')::date
$$;

-- 提出・確定できる唯一の日（前日）。
create or replace function pg_temp.t_target()
returns date language sql stable as $$
  select pg_temp.t_today() - 1
$$;

-- 卵を直接作る。
create or replace function pg_temp.t_egg(
  p_uid uuid, p_location public.egg_location, p_slot integer, p_active boolean,
  p_growth integer default 0, p_source text default 'starter')
returns uuid language plpgsql as $$
declare v_id uuid;
begin
  insert into public.eggs(
    user_id, rarity, growth_points, location, slot_index, is_active, acquired_source)
  values (p_uid, 'normal', p_growth, p_location, p_slot, p_active, p_source)
  returning id into v_id;
  return v_id;
end $$;

-- 未確定の利用データを直接作る（確定の本体 fn_finalize_day を過去日で呼ぶため。
-- 入口の fn_submit_and_finalize_day は前日ぶんしか通さない）。
create or replace function pg_temp.t_usage(
  p_uid uuid, p_date date, p_minutes integer, p_measured boolean default true)
returns void language plpgsql as $$
begin
  insert into public.usage_daily(
    user_id, usage_date, total_minutes, per_app_minutes, source_mode,
    is_finalized, is_anomaly, is_measured)
  values (p_uid, p_date, p_minutes, '{}'::jsonb, 'exact-minutes', false, false, p_measured);
end $$;

-- 加入状態を書く（本番では Webhook が service_role で書く）。
--   p_since を渡すと premium_since を明示して上書きする（トリガーは明示の値を通す）。
create or replace function pg_temp.t_premium(
  p_uid uuid, p_is_premium boolean, p_expires timestamptz, p_since timestamptz default null)
returns void language plpgsql as $$
begin
  insert into public.entitlements(user_id, is_premium, expires_at, last_synced_at)
  values (p_uid, p_is_premium, p_expires, now())
  on conflict (user_id) do update
    set is_premium = excluded.is_premium,
        expires_at = excluded.expires_at,
        last_synced_at = excluded.last_synced_at;
  if p_since is not null then
    update public.entitlements set premium_since = p_since where user_id = p_uid;
  end if;
end $$;

-- 「期限で切れた（失効の通知はまだ来ていない）」行を作る。
--   テストは1つのトランザクションなので時間を進められない。期限を過去へ書き換えると、
--   トリガーは「いま外された」と読んで premium_ended_at に now() を入れる。それを空に戻して
--   「行はそのままで、時間だけがたった」形にする（明示して書いた値はトリガーが通す）。
create or replace function pg_temp.t_expire_naturally(p_uid uuid, p_expired_at timestamptz)
returns void language plpgsql as $$
begin
  update public.entitlements set expires_at = p_expired_at where user_id = p_uid;
  update public.entitlements set premium_ended_at = null where user_id = p_uid;
end $$;

-- 未孵化の卵の数。
create or replace function pg_temp.t_unhatched(p_uid uuid)
returns integer language sql stable as $$
  select count(*)::integer from public.eggs
   where user_id = p_uid and location in ('incubating', 'storage')
$$;

-- ----------------------------------------------------------------------------
-- 0. 設定値（アプリの定数・課金画面の数字はここから決まる）
-- ----------------------------------------------------------------------------
do $$
declare
  v jsonb;
  v_ssr_premium  numeric;
  v_ssr_standard numeric;
  v_common_premium numeric;
begin
  if public.cfg('egg_growth_mode') is distinct from '"all_slots"'::jsonb then
    raise exception '[FAIL] egg_growth_mode が all_slots でない: %', public.cfg('egg_growth_mode');
  end if;
  if public.cfg('egg_welcome_fill') is distinct from '{"target":3}'::jsonb then
    raise exception '[FAIL] egg_welcome_fill が想定と違う: %', public.cfg('egg_welcome_fill');
  end if;
  v := public.cfg('egg_stamp');
  if (v ->> 'required')::integer <> 3 or v -> 'bands' is distinct from '["great","good"]'::jsonb then
    raise exception '[FAIL] egg_stamp が想定と違う: %', v;
  end if;
  v := public.cfg('premium_egg');
  if (v ->> 'interval_hours')::integer <> 72 or (v ->> 'max_pending')::integer <> 5
     or (v ->> 'first_egg_points')::integer <> 300 or v ? 'resume_grace_hours' then
    raise exception '[FAIL] premium_egg が想定と違う: %', v;
  end if;
  if public.cfg_int('gem_egg_cost', -1) <> 120 then
    raise exception '[FAIL] gem_egg_cost が 120 でない';
  end if;

  -- 卵のレア度の抽選表（0001 の値をそのまま使う）。
  v := public.cfg('egg_drop_distribution');
  if v -> 'standard' is distinct from '{"normal":0.78,"rare":0.18,"epic":0.035,"legend":0.005}'::jsonb then
    raise exception '[FAIL] egg_drop_distribution.standard が想定と違う: %', v -> 'standard';
  end if;
  if v -> 'premium' is distinct from '{"normal":0.0,"rare":0.40,"epic":0.45,"legend":0.15}'::jsonb then
    raise exception '[FAIL] egg_drop_distribution.premium が想定と違う: %', v -> 'premium';
  end if;

  -- 課金画面に書く数字が、サーバーの2つの表（卵の抽選 × 孵化の抽選）から出ること。
  --   プレミアムたまごから SSR: 7.4% / ふつうのたまごから SSR: 0.974%（約7.6倍）/
  --   プレミアムたまごでもコモンが 34%（「レア以上確定」と書けない理由）。
  select sum((e.value)::text::numeric * (d.distribution ->> 'ssr')::numeric),
         sum((e.value)::text::numeric * (d.distribution ->> 'common')::numeric)
    into v_ssr_premium, v_common_premium
    from jsonb_each(public.cfg('egg_drop_distribution') -> 'premium') e
    join public.drop_tables d on d.egg_rarity::text = e.key;
  select sum((e.value)::text::numeric * (d.distribution ->> 'ssr')::numeric)
    into v_ssr_standard
    from jsonb_each(public.cfg('egg_drop_distribution') -> 'standard') e
    join public.drop_tables d on d.egg_rarity::text = e.key;
  if round(v_ssr_premium, 4) <> 0.0740 then
    raise exception '[FAIL] プレミアムたまごの SSR 率が 7.4%% でない: %', v_ssr_premium;
  end if;
  if round(v_ssr_standard, 5) <> 0.00974 then
    raise exception '[FAIL] ふつうのたまごの SSR 率が 0.974%% でない: %', v_ssr_standard;
  end if;
  if round(v_ssr_premium / v_ssr_standard, 1) <> 7.6 then
    raise exception '[FAIL] SSR の倍率が 約7.6倍 でない: %', v_ssr_premium / v_ssr_standard;
  end if;
  if round(v_common_premium, 4) <> 0.3400 then
    raise exception '[FAIL] プレミアムたまごのコモン率が 34%% でない: %', v_common_premium;
  end if;
  raise notice '=== 0. 設定値（育ち方・スタンプ・たまご便・ジェム・抽選表・SSR 7.4%% / 約7.6倍）PASS ===';
end $$;

-- ----------------------------------------------------------------------------
-- 1. 同時育成: 枠番号つきの育成卵すべてに同じ pt。台帳は1行。二重に入らない
-- ----------------------------------------------------------------------------
do $$
declare
  u  uuid := '00000000-0000-0000-0000-00000000c001';
  u2 uuid := '00000000-0000-0000-0000-00000000c002';
  u3 uuid := '00000000-0000-0000-0000-00000000c003';
  u4 uuid := '00000000-0000-0000-0000-00000000c004';
  e1 uuid; e2 uuid; e3 uuid; e_noslot uuid; e_storage uuid;
  r jsonb;
begin
  -- 3枠 + 枠番号なしの育成中（アプリの直接更新でしか作れない）+ 保管庫。
  perform pg_temp.t_user(u);
  perform public.fn_set_usual_minutes(120);
  e1 := pg_temp.t_egg(u, 'incubating', 1, true, 0);
  e2 := pg_temp.t_egg(u, 'incubating', 2, false, 10);
  e3 := pg_temp.t_egg(u, 'incubating', 3, false, 20);
  e_noslot  := pg_temp.t_egg(u, 'incubating', null, false, 30);
  e_storage := pg_temp.t_egg(u, 'storage', null, false, 40);

  r := public.fn_submit_and_finalize_day(pg_temp.t_target(), 50, '{"com.x":50}'::jsonb, 'exact-minutes', true);
  if r ->> 'band' <> 'great' or (r ->> 'points_awarded')::integer <> 100 then
    raise exception '[FAIL] 前提: ◎100pt にならない: %', r;
  end if;
  if (select growth_points from public.eggs where id = e1) <> 100
     or (select growth_points from public.eggs where id = e2) <> 110
     or (select growth_points from public.eggs where id = e3) <> 120 then
    raise exception '[FAIL] 枠番号つきの卵3個に 100pt ずつ入っていない: % / % / %',
      (select growth_points from public.eggs where id = e1),
      (select growth_points from public.eggs where id = e2),
      (select growth_points from public.eggs where id = e3);
  end if;
  if (select growth_points from public.eggs where id = e_noslot) <> 30 then
    raise exception '[FAIL] 枠番号なしの育成中の卵が育った（枠の外で何個でも育てられる）';
  end if;
  if (select growth_points from public.eggs where id = e_storage) <> 40 then
    raise exception '[FAIL] 保管庫の卵が育った';
  end if;
  -- 台帳は1行だけ（-100）。卵ごとに行を立てていない。
  if (select count(*) from public.point_ledger
       where user_id = u and source = 'spend_incubation') <> 1
     or (select sum(amount) from public.point_ledger
          where user_id = u and source = 'spend_incubation') <> -100 then
    raise exception '[FAIL] 控除の台帳が1行（-100）になっていない';
  end if;
  -- 戻り値: 形は 0016 と同じ（egg_id はメインの卵）＋ egg_count / eggs。
  if r -> 'egg_applied' ->> 'applied_to' <> 'egg'
     or (r -> 'egg_applied' ->> 'egg_id')::uuid <> e1
     or (r -> 'egg_applied' ->> 'growth_after')::integer <> 100
     or (r -> 'egg_applied' ->> 'egg_count')::integer <> 3
     or jsonb_array_length(r -> 'egg_applied' -> 'eggs') <> 3 then
    raise exception '[FAIL] egg_applied の形が想定と違う: %', r -> 'egg_applied';
  end if;
  -- もう一度出しても増えない。
  r := public.fn_submit_and_finalize_day(pg_temp.t_target(), 50, '{"com.x":50}'::jsonb, 'exact-minutes', true);
  if (select sum(growth_points) from public.eggs where id in (e1, e2, e3)) <> 330 then
    raise exception '[FAIL] 再提出で卵に二重に入った';
  end if;

  -- 枠を入れ替えても、同じ日の pt はもう入らない（冪等キーは1日1回）。
  update public.eggs set location = 'storage', slot_index = null, is_active = false where id = e3;
  update public.eggs set slot_index = 3 where id = e_noslot;
  r := public.fn_submit_and_finalize_day(pg_temp.t_target(), 50, '{"com.x":50}'::jsonb, 'exact-minutes', true);
  if (select growth_points from public.eggs where id = e_noslot) <> 30 then
    raise exception '[FAIL] 枠を入れ替えたら同じ日の pt がもう一度入った';
  end if;

  -- active_only に切り替えると、メインの1個だけ（0016 の動き）。
  update public.app_config set value = '"active_only"'::jsonb where key = 'egg_growth_mode';
  perform pg_temp.t_user(u2);
  perform public.fn_set_usual_minutes(120);
  e1 := pg_temp.t_egg(u2, 'incubating', 1, false, 0);
  e2 := pg_temp.t_egg(u2, 'incubating', 2, true, 0);
  r := public.fn_submit_and_finalize_day(pg_temp.t_target(), 50, '{"com.x":50}'::jsonb, 'exact-minutes', true);
  update public.app_config set value = '"all_slots"'::jsonb where key = 'egg_growth_mode';
  if (select growth_points from public.eggs where id = e2) <> 100
     or (select growth_points from public.eggs where id = e1) <> 0
     or (r -> 'egg_applied' ->> 'egg_count')::integer <> 1
     or (r -> 'egg_applied' ->> 'egg_id')::uuid <> e2 then
    raise exception '[FAIL] active_only でメインの1個だけに入っていない: %', r -> 'egg_applied';
  end if;

  -- メインが居なくても、枠番号つきの卵があれば育つ（プールへ行かない）。
  perform pg_temp.t_user(u3);
  perform public.fn_set_usual_minutes(120);
  e2 := pg_temp.t_egg(u3, 'incubating', 2, false, 0);
  r := public.fn_submit_and_finalize_day(pg_temp.t_target(), 50, '{"com.x":50}'::jsonb, 'exact-minutes', true);
  if (select growth_points from public.eggs where id = e2) <> 100
     or (select pooled_points from public.profiles where id = u3) <> 0
     or (r -> 'egg_applied' ->> 'egg_id')::uuid <> e2 then
    raise exception '[FAIL] メインなし・枠番号つきの卵に入っていない: %', r -> 'egg_applied';
  end if;

  -- 育成中の卵が無ければプールへ（0016 と同じ）。
  perform pg_temp.t_user(u4);
  perform public.fn_set_usual_minutes(120);
  r := public.fn_submit_and_finalize_day(pg_temp.t_target(), 50, '{"com.x":50}'::jsonb, 'exact-minutes', true);
  if r -> 'egg_applied' ->> 'applied_to' <> 'pool'
     or (select pooled_points from public.profiles where id = u4) <> 100 then
    raise exception '[FAIL] 卵なしでプールへ入っていない: %', r -> 'egg_applied';
  end if;
  raise notice '=== 1. 同時育成（3枠に同じ pt / 台帳1行 / 枠の外は育たない / 二重なし / active_only / プール）PASS ===';
end $$;

-- ----------------------------------------------------------------------------
-- 2. 減らせた日スタンプ
-- ----------------------------------------------------------------------------
do $$
declare
  u_auto uuid := '00000000-0000-0000-0000-00000000c011';
  u_good uuid := '00000000-0000-0000-0000-00000000c012';
  u_poor uuid := '00000000-0000-0000-0000-00000000c013';
  u_unm  uuid := '00000000-0000-0000-0000-00000000c014';
  u_full uuid := '00000000-0000-0000-0000-00000000c015';
  u_days uuid := '00000000-0000-0000-0000-00000000c016';
  u_free uuid := '00000000-0000-0000-0000-00000000c017';
  u_free2 uuid := '00000000-0000-0000-0000-00000000c018';
  e1 uuid; v_new uuid;
  r jsonb;
  e public.eggs;
  i integer;
  d date;
begin
  -- 2個たまっている人が ◎ を取る → 3個目で卵が自動で届き、0 に戻る。
  perform pg_temp.t_user(u_auto);
  perform public.fn_set_usual_minutes(120);
  update public.profiles set egg_stamps = 2 where id = u_auto;
  e1 := pg_temp.t_egg(u_auto, 'incubating', 1, true, 0);
  r := public.fn_submit_and_finalize_day(pg_temp.t_target(), 50, '{"com.x":50}'::jsonb, 'exact-minutes', true);
  if (r -> 'egg_stamps' ->> 'count')::integer <> 0
     or (r -> 'egg_stamps' ->> 'required')::integer <> 3
     or (r -> 'egg_stamps' ->> 'egg_granted')::boolean is not true
     or (r -> 'egg_stamps' ->> 'added')::boolean is not true then
    raise exception '[FAIL] 3個目のスタンプで卵が届いていない: %', r -> 'egg_stamps';
  end if;
  select * into e from public.eggs where id = (r -> 'egg_stamps' ->> 'egg_id')::uuid;
  if e.user_id <> u_auto or e.acquired_source <> 'stamp' or e.location <> 'incubating'
     or e.slot_index <> 2 or e.is_active or e.growth_points <> 0 then
    raise exception '[FAIL] スタンプの卵は 空いている枠2・メインでない・0pt のはず: % % % % %',
      e.acquired_source, e.location, e.slot_index, e.is_active, e.growth_points;
  end if;
  if (select egg_stamps from public.profiles where id = u_auto) <> 0 then
    raise exception '[FAIL] 卵が届いたのにスタンプが 0 に戻っていない';
  end if;
  if (select count(*) from public.egg_grants where user_id = u_auto and source = 'stamp' and egg_id = e.id) <> 1 then
    raise exception '[FAIL] スタンプの卵の記録（egg_grants）が無い';
  end if;
  -- もとの卵にはその日の 100pt が入っている（届いた卵には入らない）。
  if (select growth_points from public.eggs where id = e1) <> 100 then
    raise exception '[FAIL] もとの卵に 100pt が入っていない';
  end if;
  -- 同じ日をもう一度出しても、スタンプも卵も増えない
  -- （確定済みの日は入口が短い戻り値で返す。スタンプの数は残高で確かめる）。
  r := public.fn_submit_and_finalize_day(pg_temp.t_target(), 50, '{"com.x":50}'::jsonb, 'exact-minutes', true);
  if (r ->> 'already_finalized')::boolean is not true
     or (select egg_stamps from public.profiles where id = u_auto) <> 0
     or (select count(*) from public.eggs where user_id = u_auto) <> 2 then
    raise exception '[FAIL] 再提出でスタンプ・卵が増えた: %', r;
  end if;

  -- ○ でも +1。
  perform pg_temp.t_user(u_good);
  perform public.fn_set_usual_minutes(120);
  r := public.fn_submit_and_finalize_day(pg_temp.t_target(), 85, '{"com.x":85}'::jsonb, 'exact-minutes', true);
  if r ->> 'band' <> 'good' or (r -> 'egg_stamps' ->> 'count')::integer <> 1 then
    raise exception '[FAIL] ○ でスタンプが 1 にならない: %', r;
  end if;
  -- △ は増えない。
  perform pg_temp.t_user(u_poor);
  perform public.fn_set_usual_minutes(120);
  r := public.fn_submit_and_finalize_day(pg_temp.t_target(), 120, '{"com.x":120}'::jsonb, 'exact-minutes', true);
  if r ->> 'band' <> 'poor' or (r -> 'egg_stamps' ->> 'count')::integer <> 0 then
    raise exception '[FAIL] △ でスタンプが増えた: %', r;
  end if;
  -- 計測なしは増えない（キーは返る）。
  perform pg_temp.t_user(u_unm);
  r := public.fn_submit_and_finalize_day(pg_temp.t_target(), 0, '{}'::jsonb, 'threshold-achievement', false);
  if r ->> 'band' <> 'unmeasured' or (r -> 'egg_stamps' ->> 'count')::integer <> 0
     or not (r ? 'welcome_eggs') then
    raise exception '[FAIL] 計測なしでスタンプが増えた／キーが無い: %', r;
  end if;

  -- 置き場所が無い（育成枠3 + 保管庫20）: スタンプは 3/3 で止まり、卵は増えない。
  perform pg_temp.t_user(u_full);
  perform public.fn_set_usual_minutes(120);
  update public.profiles set egg_stamps = 2 where id = u_full;
  perform pg_temp.t_egg(u_full, 'incubating', 1, true);
  perform pg_temp.t_egg(u_full, 'incubating', 2, false);
  perform pg_temp.t_egg(u_full, 'incubating', 3, false);
  for i in 1..20 loop
    perform pg_temp.t_egg(u_full, 'storage', null, false);
  end loop;
  r := public.fn_submit_and_finalize_day(pg_temp.t_target(), 50, '{"com.x":50}'::jsonb, 'exact-minutes', true);
  if (r -> 'egg_stamps' ->> 'count')::integer <> 3
     or (r -> 'egg_stamps' ->> 'egg_granted')::boolean
     or (select count(*) from public.eggs where user_id = u_full) <> 23 then
    raise exception '[FAIL] 満杯のとき 3/3 で止まっていない／卵が増えた: %', r -> 'egg_stamps';
  end if;
  -- 3/3 のあいだは、それ以上たまらない（◎ が来ても 3 のまま）。
  r := public.fn_egg_stamp_progress(u_full, 'great');
  if (r ->> 'count')::integer <> 3 or (r ->> 'added')::boolean then
    raise exception '[FAIL] 3/3 を超えてたまった: %', r;
  end if;
  r := public.fn_claim_stamp_egg();
  if (r ->> 'granted')::boolean or r ->> 'reason' <> 'storage_full' or (r ->> 'stamps')::integer <> 3 then
    raise exception '[FAIL] 満杯のときの受け取りは storage_full のはず: %', r;
  end if;
  -- 保管庫を1つ空ければ受け取れて、スタンプは 0 に戻る。
  delete from public.eggs
   where id = (select id from public.eggs where user_id = u_full and location = 'storage' limit 1);
  r := public.fn_claim_stamp_egg();
  if (r ->> 'granted')::boolean is not true or r ->> 'reason' <> 'granted' or (r ->> 'stamps')::integer <> 0 then
    raise exception '[FAIL] 空けたあとの受け取りに失敗: %', r;
  end if;
  select * into e from public.eggs where id = (r ->> 'egg_id')::uuid;
  if e.location <> 'storage' or e.acquired_source <> 'stamp' then
    raise exception '[FAIL] 受け取った卵が保管庫に入っていない: % %', e.location, e.acquired_source;
  end if;
  r := public.fn_claim_stamp_egg();
  if (r ->> 'granted')::boolean or r ->> 'reason' <> 'not_enough_stamps' then
    raise exception '[FAIL] スタンプが足りないときは not_enough_stamps のはず: %', r;
  end if;

  -- 3/3 で止まっていた人が場所を空けたあとに ◎ の日が確定する:
  -- たまっていた卵が届き、**その日のスタンプも数える**（0 ではなく 1 になる）。
  perform pg_temp.t_user(u_free);
  update public.profiles set egg_stamps = 3 where id = u_free;
  r := public.fn_egg_stamp_progress(u_free, 'great');
  if (r ->> 'egg_granted')::boolean is not true or (r ->> 'added')::boolean is not true
     or (r ->> 'count')::integer <> 1
     or (select egg_stamps from public.profiles where id = u_free) <> 1
     or (select count(*) from public.eggs where user_id = u_free and acquired_source = 'stamp') <> 1 then
    raise exception '[FAIL] 空けたあとの確定で、その日のスタンプを取りこぼした: %', r;
  end if;
  -- △ の日なら、卵だけ届いて 0 に戻る（スタンプは増えない）。
  perform pg_temp.t_user(u_free2);
  update public.profiles set egg_stamps = 3 where id = u_free2;
  r := public.fn_egg_stamp_progress(u_free2, 'poor');
  if (r ->> 'egg_granted')::boolean is not true or (r ->> 'added')::boolean
     or (r ->> 'count')::integer <> 0 then
    raise exception '[FAIL] △ の日: 卵だけ届いて 0 に戻るはず: %', r;
  end if;
  -- 1回の呼び出しで置く卵は1個まで（required を 1 にしても、2個は出ない）。
  update public.app_config set value = '{"required":1,"bands":["great","good"]}'::jsonb
   where key = 'egg_stamp';
  update public.profiles set egg_stamps = 1 where id = u_free2;
  r := public.fn_egg_stamp_progress(u_free2, 'great');
  update public.app_config set value = '{"required":3,"bands":["great","good"]}'::jsonb
   where key = 'egg_stamp';
  if (r ->> 'egg_granted')::boolean is not true or (r ->> 'count')::integer <> 1
     or (select count(*) from public.eggs where user_id = u_free2 and acquired_source = 'stamp') <> 2 then
    raise exception '[FAIL] 1回の呼び出しで卵が2個出た／スタンプが残っていない: %', r;
  end if;
  update public.profiles set egg_stamps = 0 where id = u_free2;

  -- 4日続けて ◎（確定の本体を過去日で呼ぶ）: 3日目に卵が届き、4日目は2個とも育つ。
  perform pg_temp.t_user(u_days);
  perform public.fn_set_usual_minutes(120);
  e1 := pg_temp.t_egg(u_days, 'incubating', 1, true, 0);
  for i in 0..3 loop
    d := pg_temp.t_target() - 3 + i;
    perform pg_temp.t_usage(u_days, d, 50);
    r := public.fn_finalize_day(d);
    if r ->> 'band' <> 'great' then
      raise exception '[FAIL] 前提: % 日目が ◎ にならない: %', i + 1, r;
    end if;
    if i = 1 and (r -> 'egg_stamps' ->> 'count')::integer <> 2 then
      raise exception '[FAIL] 2日目でスタンプが 2 にならない: %', r -> 'egg_stamps';
    end if;
    if i = 2 then
      if (r -> 'egg_stamps' ->> 'egg_granted')::boolean is not true then
        raise exception '[FAIL] 3日目で卵が届かない: %', r -> 'egg_stamps';
      end if;
      v_new := (r -> 'egg_stamps' ->> 'egg_id')::uuid;
    end if;
  end loop;
  if (select growth_points from public.eggs where id = e1) <> 400
     or (select growth_points from public.eggs where id = v_new) <> 100
     or (select egg_stamps from public.profiles where id = u_days) <> 1 then
    raise exception '[FAIL] 4日後: もとの卵 400 / 届いた卵 100 / スタンプ 1 のはず: % / % / %',
      (select growth_points from public.eggs where id = e1),
      (select growth_points from public.eggs where id = v_new),
      (select egg_stamps from public.profiles where id = u_days);
  end if;
  if (select count(*) from public.point_ledger where user_id = u_days and source = 'spend_incubation') <> 4 then
    raise exception '[FAIL] 控除の台帳が1日1行（4行）になっていない';
  end if;
  -- 確定の本体を同じ日でもう一度呼んでも、スタンプも成長ptも増えない（返すキーは同じ）。
  r := public.fn_finalize_day(d);
  if (r ->> 'already_finalized')::boolean is not true
     or (r -> 'egg_stamps' ->> 'count')::integer <> 1
     or (r -> 'egg_stamps' ->> 'added')::boolean
     or (select growth_points from public.eggs where id = e1) <> 400
     or (select growth_points from public.eggs where id = v_new) <> 100 then
    raise exception '[FAIL] 同じ日の再確定でスタンプ・成長ptが増えた: %', r;
  end if;
  raise notice '=== 2. スタンプ（◎○で+1 / 3個で卵 / △・計測なしは増えない / 満杯は3/3で止まる / 再提出で増えない）PASS ===';
end $$;

-- ----------------------------------------------------------------------------
-- 3. 最初の3個（孵化したことのある人に、未孵化が3個になるまで1人1回）
-- ----------------------------------------------------------------------------
do $$
declare
  u_never uuid := '00000000-0000-0000-0000-00000000c021';
  u_hatch uuid := '00000000-0000-0000-0000-00000000c022';
  u_part  uuid := '00000000-0000-0000-0000-00000000c023';
  u_have  uuid := '00000000-0000-0000-0000-00000000c024';
  u_fin   uuid := '00000000-0000-0000-0000-00000000c025';
  u_ens   uuid := '00000000-0000-0000-0000-00000000c026';
  u_new   uuid := '00000000-0000-0000-0000-00000000c027';
  e1 uuid;
  r jsonb;
  v_rar public.egg_rarity[];
begin
  -- 孵化したことが無い人には配らない（印も付けない）。
  perform pg_temp.t_user(u_never);
  perform pg_temp.t_egg(u_never, 'incubating', 1, true, 0);
  r := public.fn_egg_supply_status();
  if (r -> 'welcome' ->> 'granted')::integer <> 0 or pg_temp.t_unhatched(u_never) <> 1
     or (select welcome_eggs_granted_at from public.profiles where id = u_never) is not null then
    raise exception '[FAIL] 孵化したことの無い人に配った／印が付いた: %', r -> 'welcome';
  end if;

  -- 最初の孵化の直後に3個届く（育成枠 1〜3・メインは1個・レア度の高い順）。
  perform pg_temp.t_user(u_hatch);
  e1 := pg_temp.t_egg(u_hatch, 'incubating', 1, true, 500);
  r := public.fn_hatch_egg(e1);
  if (r ->> 'welcome_eggs')::integer <> 3 or pg_temp.t_unhatched(u_hatch) <> 3 then
    raise exception '[FAIL] 最初の孵化で3個届いていない: % / 未孵化 %', r ->> 'welcome_eggs', pg_temp.t_unhatched(u_hatch);
  end if;
  if (select count(*) from public.eggs
       where user_id = u_hatch and location = 'incubating' and slot_index between 1 and 3
         and acquired_source = 'welcome' and growth_points = 0) <> 3
     or (select count(*) from public.eggs where user_id = u_hatch and is_active) <> 1
     or (select slot_index from public.eggs where user_id = u_hatch and is_active) <> 1 then
    raise exception '[FAIL] 届いた3個が 育成枠1〜3・welcome・メインは枠1 になっていない';
  end if;
  select array_agg(rarity order by slot_index) into v_rar
    from public.eggs where user_id = u_hatch and location = 'incubating';
  if v_rar[1] < v_rar[2] or v_rar[2] < v_rar[3] then
    raise exception '[FAIL] レア度の高い順に枠へ入っていない: %', v_rar;
  end if;
  if (select welcome_eggs_granted_at from public.profiles where id = u_hatch) is null
     or (select count(*) from public.egg_grants where user_id = u_hatch and source = 'welcome') <> 3 then
    raise exception '[FAIL] 配った印／記録が無い';
  end if;
  -- 2回目の孵化では配らない（1人1回）。
  select id into e1 from public.eggs where user_id = u_hatch and is_active;
  update public.eggs set growth_points = 500 where id = e1;
  r := public.fn_hatch_egg(e1);
  if (r ->> 'welcome_eggs')::integer <> 0 or pg_temp.t_unhatched(u_hatch) <> 2 then
    raise exception '[FAIL] 2回目の孵化で配り直した: % / 未孵化 %', r ->> 'welcome_eggs', pg_temp.t_unhatched(u_hatch);
  end if;

  -- 2個持っている人には1個だけ（3個になるまで）。2回呼んでも1回ぶん。
  perform pg_temp.t_user(u_part);
  perform pg_temp.t_egg(u_part, 'hatched', null, false, 0);
  perform pg_temp.t_egg(u_part, 'incubating', 1, true, 0);
  perform pg_temp.t_egg(u_part, 'storage', null, false, 0);
  r := public.fn_egg_supply_status();
  if (r -> 'welcome' ->> 'granted')::integer <> 1 or pg_temp.t_unhatched(u_part) <> 3 then
    raise exception '[FAIL] 2個持ちに1個だけ足すはず: % / 未孵化 %', r -> 'welcome', pg_temp.t_unhatched(u_part);
  end if;
  r := public.fn_egg_supply_status();
  if (r -> 'welcome' ->> 'granted')::integer <> 0 or pg_temp.t_unhatched(u_part) <> 3 then
    raise exception '[FAIL] 2回目の呼び出しで配り直した: %', r -> 'welcome';
  end if;

  -- 既に3個以上ある人は 0 個で「配った」ことにする（あとで減っても配り直さない）。
  perform pg_temp.t_user(u_have);
  perform pg_temp.t_egg(u_have, 'hatched', null, false, 0);
  perform pg_temp.t_egg(u_have, 'incubating', 1, true, 0);
  perform pg_temp.t_egg(u_have, 'incubating', 2, false, 0);
  perform pg_temp.t_egg(u_have, 'storage', null, false, 0);
  r := public.fn_egg_supply_status();
  if (r -> 'welcome' ->> 'granted')::integer <> 0
     or (select welcome_eggs_granted_at from public.profiles where id = u_have) is null then
    raise exception '[FAIL] 3個持ちは 0 個で印が付くはず: %', r -> 'welcome';
  end if;
  delete from public.eggs where user_id = u_have and location = 'storage';
  r := public.fn_egg_supply_status();
  if (r -> 'welcome' ->> 'granted')::integer <> 0 or pg_temp.t_unhatched(u_have) <> 2 then
    raise exception '[FAIL] 減ったあとに配り直した: %', r -> 'welcome';
  end if;

  -- 古いアプリ（1.3.0）のままの人: 次の確定で届く。届いた卵にその日の pt は入らない。
  perform pg_temp.t_user(u_fin);
  perform public.fn_set_usual_minutes(120);
  perform pg_temp.t_egg(u_fin, 'hatched', null, false, 0);
  e1 := pg_temp.t_egg(u_fin, 'incubating', 1, true, 0);
  r := public.fn_submit_and_finalize_day(pg_temp.t_target(), 50, '{"com.x":50}'::jsonb, 'exact-minutes', true);
  if (r ->> 'welcome_eggs')::integer <> 2 or pg_temp.t_unhatched(u_fin) <> 3 then
    raise exception '[FAIL] 確定で「最初の3個」が届いていない: %', r ->> 'welcome_eggs';
  end if;
  if (select growth_points from public.eggs where id = e1) <> 100
     or (select count(*) from public.eggs
          where user_id = u_fin and acquired_source = 'welcome' and growth_points = 0) <> 2 then
    raise exception '[FAIL] もとの卵 100 / 届いた卵 0 のはず';
  end if;

  -- 古いアプリが「巣が空」で卵の保証を呼んだとき: ノーマル1個ではなく3個届く。
  perform pg_temp.t_user(u_ens);
  perform pg_temp.t_egg(u_ens, 'hatched', null, false, 0);
  r := public.fn_ensure_first_egg();
  if (r ->> 'granted')::boolean is not true or r ->> 'reason' <> 'granted'
     or (r ->> 'is_first_ever')::boolean or (r ->> 'welcome_eggs')::integer <> 3
     or r ->> 'egg_id' is null then
    raise exception '[FAIL] 卵の保証で「最初の3個」が届いていない: %', r;
  end if;
  if pg_temp.t_unhatched(u_ens) <> 3
     or (select count(*) from public.eggs where user_id = u_ens and acquired_source = 'starter'
                                              and location <> 'hatched') <> 0 then
    raise exception '[FAIL] 3個のほかにノーマルの補充が入った';
  end if;
  if (r ->> 'egg_id')::uuid <> (select id from public.eggs where user_id = u_ens and is_active) then
    raise exception '[FAIL] 卵の保証が返す egg_id がメインの卵でない';
  end if;

  -- 新規の人は今までどおり: 最初の卵1個（is_first_ever=true）。3個は配らない。
  perform pg_temp.t_user(u_new);
  r := public.fn_ensure_first_egg();
  if (r ->> 'granted')::boolean is not true or (r ->> 'is_first_ever')::boolean is not true
     or pg_temp.t_unhatched(u_new) <> 1 then
    raise exception '[FAIL] 新規の人の最初の卵が今までどおりでない: %', r;
  end if;
  raise notice '=== 3. 最初の3個（孵化の直後 / 3個になるまで / 1人1回 / 確定・卵の保証からも / 新規は今までどおり）PASS ===';
end $$;

-- ----------------------------------------------------------------------------
-- 4. メインの卵が孵化したら、残りの枠番号つきの卵がメインになる
-- ----------------------------------------------------------------------------
do $$
declare
  u uuid := '00000000-0000-0000-0000-00000000c031';
  e1 uuid; e2 uuid; e3 uuid;
  r jsonb;
begin
  perform pg_temp.t_user(u);
  -- 「最初の3個」が混ざらないよう、配り済みにしておく。
  update public.profiles set welcome_eggs_granted_at = now() where id = u;
  e1 := pg_temp.t_egg(u, 'incubating', 1, true, 500);
  e2 := pg_temp.t_egg(u, 'incubating', 2, false, 120);
  e3 := pg_temp.t_egg(u, 'incubating', 3, false, 0);

  r := public.fn_hatch_egg(e1);
  if not (r ?& array['species', 'is_shiny', 'is_new_dex_entry', 'from_egg_id'])
     or not (r -> 'species' ?& array['id', 'family', 'rarity', 'name', 'sort_order']) then
    raise exception '[FAIL] 孵化の戻り値から既存のキーが消えた: %', r;
  end if;
  if (select id from public.eggs where user_id = u and is_active) is distinct from e2 then
    raise exception '[FAIL] メインが孵化したのに、枠2の卵がメインになっていない';
  end if;
  if (select growth_points from public.eggs where id = e2) <> 120 then
    raise exception '[FAIL] メインの切り替えで成長ptが変わった';
  end if;

  -- メインでない卵を孵化しても、メインは変わらない。
  update public.eggs set growth_points = 500 where id = e3;
  perform public.fn_hatch_egg(e3);
  if (select id from public.eggs where user_id = u and is_active) is distinct from e2 then
    raise exception '[FAIL] メインでない卵の孵化でメインが変わった';
  end if;

  -- 最後の1個を孵化しても落ちない（メインなし）。
  update public.eggs set growth_points = 500 where id = e2;
  perform public.fn_hatch_egg(e2);
  if exists (select 1 from public.eggs where user_id = u and is_active)
     or pg_temp.t_unhatched(u) <> 0 then
    raise exception '[FAIL] 全部孵化したあとにメインが残っている';
  end if;
  raise notice '=== 4. メインの自動切り替え（孵化の戻り値は既存のキーを保つ）PASS ===';
end $$;

-- ----------------------------------------------------------------------------
-- 5. プレミアムたまご便
-- ----------------------------------------------------------------------------
do $$
declare
  u      uuid := '00000000-0000-0000-0000-00000000c041';
  u_cap  uuid := '00000000-0000-0000-0000-00000000c042';
  u_exp  uuid := '00000000-0000-0000-0000-00000000c043';
  u_full uuid := '00000000-0000-0000-0000-00000000c044';
  r jsonb; s jsonb;
  e public.eggs;
  i integer;
  v_last timestamptz;
begin
  -- 未加入: 受け取れない。
  perform pg_temp.t_user(u);
  r := public.fn_claim_premium_eggs();
  if (r ->> 'granted')::integer <> 0 or r ->> 'reason' <> 'not_premium' then
    raise exception '[FAIL] 未加入なのに受け取れた: %', r;
  end if;
  s := public.fn_egg_supply_status() -> 'premium';
  if (s ->> 'active')::boolean or (s ->> 'pending')::integer <> 0 or s ->> 'next_at' is not null then
    raise exception '[FAIL] 未加入の状態が想定と違う: %', s;
  end if;

  -- 加入した直後: はじめての1個（300pt）だけがすぐ受け取れる。次は 72 時間後。
  perform pg_temp.t_premium(u, true, now() + interval '30 days');
  if (select premium_since from public.entitlements where user_id = u) is distinct from now() then
    raise exception '[FAIL] 加入したとき premium_since が入っていない';
  end if;
  s := public.fn_egg_supply_status() -> 'premium';
  if (s ->> 'active')::boolean is not true or (s ->> 'pending')::integer <> 1
     or (s ->> 'first_pending')::boolean is not true
     or (s ->> 'next_at')::timestamptz <> now() + interval '72 hours'
     or (s ->> 'interval_hours')::integer <> 72 or (s ->> 'max_pending')::integer <> 5
     or (s ->> 'first_egg_points')::integer <> 300 then
    raise exception '[FAIL] 加入直後の状態が想定と違う: %', s;
  end if;
  r := public.fn_claim_premium_eggs();
  if (r ->> 'granted')::integer <> 1 or (r ->> 'first_egg')::boolean is not true
     or r ->> 'reason' <> 'granted' or (r ->> 'pending')::integer <> 0
     or jsonb_array_length(r -> 'egg_ids') <> 1 then
    raise exception '[FAIL] はじめての1個を受け取れない: %', r;
  end if;
  select * into e from public.eggs where id = (r -> 'egg_ids' ->> 0)::uuid;
  if e.user_id <> u or e.acquired_source <> 'premium' or e.growth_points <> 300
     or e.rarity = 'normal' or e.location <> 'incubating' or e.slot_index <> 1 or e.is_active is not true then
    raise exception '[FAIL] はじめての1個は プレミアム・300pt・ノーマル以外・枠1・メイン のはず: % % % % %',
      e.acquired_source, e.growth_points, e.rarity, e.location, e.slot_index;
  end if;
  if (select premium_first_egg_at from public.profiles where id = u) is null
     or (select premium_egg_last_at from public.profiles where id = u) is not null then
    raise exception '[FAIL] はじめての1個で 印が付いていない／配達の時計が動いた';
  end if;
  -- 続けて呼んでも出ない（二重に出ない）。
  r := public.fn_claim_premium_eggs();
  if (r ->> 'granted')::integer <> 0 or r ->> 'reason' <> 'nothing_pending'
     or (r ->> 'next_at')::timestamptz <> now() + interval '72 hours' then
    raise exception '[FAIL] 続けて呼んだら出た／次の時刻が違う: %', r;
  end if;
  if (select count(*) from public.eggs where user_id = u) <> 1
     or (select count(*) from public.egg_grants where user_id = u) <> 1 then
    raise exception '[FAIL] 卵・記録が1個ぶんでない';
  end if;

  -- 加入から 73 時間: 配達ぶんが1個。受け取ると時計は「加入 + 72時間」へ進む（端数は残る）。
  perform pg_temp.t_premium(u, true, now() + interval '30 days', now() - interval '73 hours');
  s := public.fn_egg_supply_status() -> 'premium';
  if (s ->> 'pending')::integer <> 1 or (s ->> 'first_pending')::boolean
     or (s ->> 'next_at')::timestamptz <> now() + interval '71 hours' then
    raise exception '[FAIL] 73時間後の状態が想定と違う: %', s;
  end if;
  r := public.fn_claim_premium_eggs();
  if (r ->> 'granted')::integer <> 1 or (r ->> 'first_egg')::boolean
     or (r ->> 'pending')::integer <> 0
     or (r ->> 'next_at')::timestamptz <> now() + interval '71 hours' then
    raise exception '[FAIL] 配達ぶんを受け取れない／次の時刻が違う: %', r;
  end if;
  select * into e from public.eggs where id = (r -> 'egg_ids' ->> 0)::uuid;
  if e.acquired_source <> 'premium' or e.growth_points <> 0 or e.rarity = 'normal' then
    raise exception '[FAIL] 配達ぶんは プレミアム・0pt・ノーマル以外 のはず: % % %',
      e.acquired_source, e.growth_points, e.rarity;
  end if;
  select premium_egg_last_at into v_last from public.profiles where id = u;
  if v_last is distinct from now() - interval '1 hour' then
    raise exception '[FAIL] 時計が「加入 + 72時間」になっていない: %', v_last;
  end if;
  r := public.fn_claim_premium_eggs();
  if (r ->> 'granted')::integer <> 0 or r ->> 'reason' <> 'nothing_pending' then
    raise exception '[FAIL] 配達ぶんが二重に出た: %', r;
  end if;

  -- 解約して 100 時間たってから入り直す: 外れていたあいだのぶんは届かない。外れた時点で
  -- たまっていた時間（1時間）だけを引き継ぐ。はじめての1個も二度は出ない。
  perform pg_temp.t_premium(u, false, now() - interval '100 hours');
  r := public.fn_claim_premium_eggs();
  if r ->> 'reason' <> 'not_premium' then
    raise exception '[FAIL] 解約後に受け取れた: %', r;
  end if;
  --   「100 時間前に外れた」形にそろえる: 加入は 173 時間前・最後に届けたのは 101 時間前・
  --   外れたのは 100 時間前（＝外れた時点でたまっていたのは 1 時間）。
  update public.entitlements
     set premium_since = now() - interval '173 hours',
         premium_ended_at = now() - interval '100 hours'
   where user_id = u;
  update public.profiles set premium_egg_last_at = now() - interval '101 hours' where id = u;
  perform pg_temp.t_premium(u, true, now() + interval '30 days');
  if (select premium_since from public.entitlements where user_id = u)
       is distinct from now() - interval '1 hour'
     or (select premium_ended_at from public.entitlements where user_id = u) is not null then
    raise exception '[FAIL] 入り直しで、時計が「たまっていた1時間ぶんだけ手前」になっていない: %',
      (select premium_since from public.entitlements where user_id = u);
  end if;
  s := public.fn_egg_supply_status() -> 'premium';
  if (s ->> 'pending')::integer <> 0 or (s ->> 'first_pending')::boolean
     or (s ->> 'next_at')::timestamptz <> now() + interval '71 hours' then
    raise exception '[FAIL] 入り直した直後に解約中のぶんが届く／はじめての1個がもう一度出る: %', s;
  end if;

  -- ずっと受け取らなかった人: ためておけるのは5個（はじめての1個 + 配達4個）。
  perform pg_temp.t_user(u_cap);
  perform pg_temp.t_premium(u_cap, true, null, now() - interval '1000 hours');   -- 期限なし（審査用の扱い）
  s := public.fn_egg_supply_status() -> 'premium';
  if (s ->> 'pending')::integer <> 5 or s ->> 'next_at' is not null then
    raise exception '[FAIL] ためておけるのは5個のはず: %', s;
  end if;
  r := public.fn_claim_premium_eggs();
  if (r ->> 'granted')::integer <> 5 or (r ->> 'first_egg')::boolean is not true
     or (r ->> 'pending')::integer <> 0
     or (r ->> 'next_at')::timestamptz <> now() + interval '72 hours' then
    raise exception '[FAIL] 5個まとめて受け取れない／受け取ったあとの時計が違う: %', r;
  end if;
  if (select count(*) from public.eggs where user_id = u_cap and acquired_source = 'premium') <> 5
     or (select count(*) from public.eggs where user_id = u_cap and location = 'incubating') <> 3
     or (select count(*) from public.eggs where user_id = u_cap and location = 'storage') <> 2
     or (select count(*) from public.eggs where user_id = u_cap and rarity = 'normal') <> 0
     or (select count(*) from public.eggs where user_id = u_cap and growth_points = 300) <> 1 then
    raise exception '[FAIL] 5個の置き場所・レア度・300pt の個数が想定と違う';
  end if;
  if (select premium_egg_last_at from public.profiles where id = u_cap) is distinct from now() then
    raise exception '[FAIL] 上限を超えてたまった時間が捨てられていない';
  end if;
  -- はじめての1個を受け取り済みなら、配達ぶんだけで5個まで。
  update public.profiles set premium_egg_last_at = now() - interval '1000 hours' where id = u_cap;
  s := public.fn_egg_supply_status() -> 'premium';
  if (s ->> 'pending')::integer <> 5 or (s ->> 'first_pending')::boolean then
    raise exception '[FAIL] 受け取り済みの人の上限が5個でない: %', s;
  end if;

  -- 期限切れ（失効の通知が届いていない行）: 加入中として扱わない。
  perform pg_temp.t_user(u_exp);
  perform pg_temp.t_premium(u_exp, true, now() - interval '1 hour', now() - interval '500 hours');
  r := public.fn_claim_premium_eggs();
  if r ->> 'reason' <> 'not_premium' or (public.fn_egg_supply_status() -> 'premium' ->> 'active')::boolean then
    raise exception '[FAIL] 期限切れなのに加入中として扱った: %', r;
  end if;

  -- 保管庫が 20 個ある人が加入した: 育成枠の空き → 保管庫（上限 200）の順に入る。
  perform pg_temp.t_user(u_full);
  perform pg_temp.t_egg(u_full, 'incubating', 1, true);
  perform pg_temp.t_egg(u_full, 'incubating', 2, false);
  for i in 1..20 loop
    perform pg_temp.t_egg(u_full, 'storage', null, false);
  end loop;
  perform pg_temp.t_premium(u_full, true, now() - interval '1 hour');   -- まず期限切れ
  if (public.fn_egg_supply_status() -> 'storage' ->> 'limit')::integer <> 20 then
    raise exception '[FAIL] 期限切れの人の保管上限が 20 でない';
  end if;
  -- 加入中にすると保管上限は 200。育成枠の空き（1つ）へ先に入り、残りは保管庫へ入る。
  -- （置き場所が本当に無いときの動きは、次の 5b で確かめる）
  perform pg_temp.t_premium(u_full, true, now() + interval '30 days', now() - interval '1000 hours');
  r := public.fn_claim_premium_eggs();
  if (r ->> 'granted')::integer <> 5 or (r ->> 'first_egg')::boolean is not true then
    raise exception '[FAIL] 加入中（保管 200）の人が5個受け取れない: %', r;
  end if;
  if (select count(*) from public.eggs where user_id = u_full and location = 'incubating') <> 3
     or (select count(*) from public.eggs where user_id = u_full and location = 'storage') <> 24 then
    raise exception '[FAIL] 5個が 枠1つ + 保管庫4つ に入っていない';
  end if;
  raise notice '=== 5. たまご便（未加入は不可 / はじめての1個300pt / 72時間に1個 / 5個まで / 二重なし / 入り直し / 期限切れ）PASS ===';
end $$;

-- 5b. 置き場所が無いとき（加入中の保管上限を一時的に小さくして満杯を作る）
do $$
declare
  u uuid := '00000000-0000-0000-0000-00000000c045';
  r jsonb;
  i integer;
  v_before integer;
begin
  update public.app_config set value = '5'::jsonb where key = 'storage_slots_premium';
  perform pg_temp.t_user(u);
  perform pg_temp.t_premium(u, true, now() + interval '30 days', now() - interval '1000 hours');
  perform pg_temp.t_egg(u, 'incubating', 1, true);
  perform pg_temp.t_egg(u, 'incubating', 2, false);
  for i in 1..5 loop
    perform pg_temp.t_egg(u, 'storage', null, false);
  end loop;
  -- 空きは育成枠3だけ。はじめての1個はそこへ入り、配達ぶんは置けない。
  r := public.fn_claim_premium_eggs();
  if (r ->> 'granted')::integer <> 1 or (r ->> 'first_egg')::boolean is not true
     or r ->> 'reason' <> 'granted' or (r ->> 'pending')::integer <> 5 then
    raise exception '[FAIL] 置けたぶん（1個）だけ届くはず: %', r;
  end if;
  if (select premium_egg_last_at from public.profiles where id = u) is not null then
    raise exception '[FAIL] 置けなかった配達ぶんで時計が進んだ';
  end if;
  select count(*)::integer into v_before from public.eggs where user_id = u;
  -- 満杯のまま呼ぶ: 何も届かず、残りは消えない。記録も残らない。
  r := public.fn_claim_premium_eggs();
  if (r ->> 'granted')::integer <> 0 or r ->> 'reason' <> 'storage_full'
     or (r ->> 'pending')::integer <> 5 then
    raise exception '[FAIL] 満杯のときは storage_full・残りはそのまま のはず: %', r;
  end if;
  if (select count(*) from public.eggs where user_id = u) <> v_before
     or (select count(*) from public.egg_grants where user_id = u) <> 1 then
    raise exception '[FAIL] 満杯なのに卵・記録が増えた';
  end if;
  -- 1つ空けると1個だけ届き、残りは4個。
  delete from public.eggs
   where id = (select id from public.eggs where user_id = u and location = 'storage' limit 1);
  r := public.fn_claim_premium_eggs();
  update public.app_config set value = '200'::jsonb where key = 'storage_slots_premium';
  if (r ->> 'granted')::integer <> 1 or (r ->> 'first_egg')::boolean
     or (r ->> 'pending')::integer <> 4 then
    raise exception '[FAIL] 空けたぶん（1個）だけ届き、残り4個のはず: %', r;
  end if;
  if (select count(*) from public.egg_grants where user_id = u and egg_id is not null) <> 2 then
    raise exception '[FAIL] 届いた卵の記録が2件でない';
  end if;
  raise notice '=== 5b. たまご便（置けたぶんだけ届く / 残りは消えない / 時計は置けたぶんだけ進む）PASS ===';
end $$;

-- 5c. 配った記録だけが先にあるとき（印の列・時計が遅れていた）: 卵は出さず、印と時計を直す
do $$
declare
  u uuid := '00000000-0000-0000-0000-00000000c046';
  r jsonb;
begin
  perform pg_temp.t_user(u);
  perform pg_temp.t_premium(u, true, now() + interval '30 days', now() - interval '80 hours');
  -- はじめての1個と、最初の配達ぶん（加入 + 72時間）は、記録の上では届け済み。
  insert into public.egg_grants(user_id, source, grant_key)
  values (u, 'premium_first', u::text || ':premium_first');
  insert into public.egg_grants(user_id, source, grant_key)
  values (u, 'premium', u::text || ':premium:'
          || to_char((now() - interval '8 hours') at time zone 'UTC', 'YYYYMMDD"T"HH24MISS'));
  r := public.fn_claim_premium_eggs();
  if (r ->> 'granted')::integer <> 0
     or exists (select 1 from public.eggs where user_id = u)
     or (select premium_first_egg_at from public.profiles where id = u) is null
     or (select premium_egg_last_at from public.profiles where id = u)
          is distinct from now() - interval '8 hours' then
    raise exception '[FAIL] 記録が先にある配達ぶんで、卵が出た／印・時計が直っていない: %', r;
  end if;
  raise notice '=== 5c. たまご便（記録が先にある配達ぶんは二度出さない・印と時計を直す）PASS ===';
end $$;

-- ----------------------------------------------------------------------------
-- 6. ジェム交換（120ジェムでプレミアムたまご1個）
-- ----------------------------------------------------------------------------
do $$
declare
  u      uuid := '00000000-0000-0000-0000-00000000c051';
  u_full uuid := '00000000-0000-0000-0000-00000000c052';
  r jsonb;
  r2 jsonb;
  e public.eggs;
  i integer;
  rid uuid := gen_random_uuid();
begin
  perform pg_temp.t_user(u);
  update public.profiles set gem_balance = 100 where id = u;
  r := public.fn_buy_premium_egg(rid);
  if (r ->> 'granted')::boolean or r ->> 'reason' <> 'insufficient_gems'
     or (r ->> 'gem_balance')::integer <> 100 or (r ->> 'cost')::integer <> 120
     or (r ->> 'replayed')::boolean
     or (select count(*) from public.eggs where user_id = u) <> 0
     or (select count(*) from public.egg_grants where user_id = u) <> 0 then
    raise exception '[FAIL] ジェムが足りないのに交換できた／残高が動いた／番号を記録した: %', r;
  end if;

  -- 交換できなかった番号は記録していないので、同じ番号であとからやり直せる。
  update public.profiles set gem_balance = 250 where id = u;
  r := public.fn_buy_premium_egg(rid);
  if (r ->> 'granted')::boolean is not true or (r ->> 'gem_balance')::integer <> 130
     or (r ->> 'replayed')::boolean then
    raise exception '[FAIL] 交換に失敗／120 引かれていない: %', r;
  end if;

  -- 同じ番号をもう一度受け取ったら（返事が届かずにやり直した・二重に押した）、
  -- 前の結果を返して、もう一度は引かない。卵も増えない。
  r2 := public.fn_buy_premium_egg(rid);
  if (r2 ->> 'granted')::boolean is not true or (r2 ->> 'replayed')::boolean is not true
     or r2 ->> 'egg_id' is distinct from r ->> 'egg_id'
     or (r2 ->> 'gem_balance')::integer <> 130 or (r2 ->> 'cost')::integer <> 120
     or (select gem_balance from public.profiles where id = u) <> 130
     or (select count(*) from public.eggs where user_id = u) <> 1
     or (select count(*) from public.egg_grants where user_id = u and source = 'gem') <> 1 then
    raise exception '[FAIL] 同じ番号の2回目で、もう一度引いた／卵が増えた: %', r2;
  end if;

  -- 番号なしは受け付けない。
  begin
    r2 := public.fn_buy_premium_egg(null);
    raise exception '[FAIL] 番号なしで交換できた: %', r2;
  exception when sqlstate '22023' then
    null;
  end;
  if (select gem_balance from public.profiles where id = u) <> 130 then
    raise exception '[FAIL] 番号なしの呼び出しで残高が動いた';
  end if;
  select * into e from public.eggs where id = (r ->> 'egg_id')::uuid;
  if e.user_id <> u or e.acquired_source <> 'premium' or e.rarity = 'normal' or e.growth_points <> 0 then
    raise exception '[FAIL] 交換の卵は プレミアム・ノーマル以外・0pt のはず: % % %',
      e.acquired_source, e.rarity, e.growth_points;
  end if;
  if (select gem_balance from public.profiles where id = u) <> 130
     or (select count(*) from public.egg_grants
          where user_id = u and source = 'gem' and egg_id = e.id
            and (meta ->> 'cost')::integer = 120) <> 1 then
    raise exception '[FAIL] 残高／交換の記録が想定と違う';
  end if;
  -- 加入していなくても使える。別の番号の2回目で残り 10、3回目は足りない。
  r := public.fn_buy_premium_egg(gen_random_uuid());
  if (r ->> 'granted')::boolean is not true or (r ->> 'gem_balance')::integer <> 10
     or (r ->> 'replayed')::boolean then
    raise exception '[FAIL] 2回目の交換に失敗: %', r;
  end if;
  r := public.fn_buy_premium_egg(gen_random_uuid());
  if (r ->> 'granted')::boolean or r ->> 'reason' <> 'insufficient_gems' then
    raise exception '[FAIL] 残り 10 で交換できた: %', r;
  end if;

  -- 置き場所が無いときは引かない。
  perform pg_temp.t_user(u_full);
  update public.profiles set gem_balance = 500 where id = u_full;
  perform pg_temp.t_egg(u_full, 'incubating', 1, true);
  perform pg_temp.t_egg(u_full, 'incubating', 2, false);
  perform pg_temp.t_egg(u_full, 'incubating', 3, false);
  for i in 1..20 loop
    perform pg_temp.t_egg(u_full, 'storage', null, false);
  end loop;
  r := public.fn_buy_premium_egg(gen_random_uuid());
  if (r ->> 'granted')::boolean or r ->> 'reason' <> 'storage_full'
     or (select gem_balance from public.profiles where id = u_full) <> 500
     or (select count(*) from public.eggs where user_id = u_full) <> 23 then
    raise exception '[FAIL] 満杯なのに交換できた／ジェムが引かれた: %', r;
  end if;

  -- 値段が 0 以下の設定では交換させない（ただで配らない）。
  update public.app_config set value = '0'::jsonb where key = 'gem_egg_cost';
  perform set_config('request.jwt.claim.sub', u::text, false);
  r := public.fn_buy_premium_egg(gen_random_uuid());
  update public.app_config set value = '120'::jsonb where key = 'gem_egg_cost';
  if (r ->> 'granted')::boolean or r ->> 'reason' <> 'unavailable' then
    raise exception '[FAIL] 値段 0 で交換できた: %', r;
  end if;

  -- ほかの人が同じ番号を使っても、その人の1回ぶんとして交換できる（番号は本人ごと）。
  update public.profiles set gem_balance = 500 where id = u_full;
  delete from public.eggs
   where id = (select id from public.eggs where user_id = u_full and location = 'storage' limit 1);
  perform set_config('request.jwt.claim.sub', u_full::text, false);
  r := public.fn_buy_premium_egg(rid);
  if (r ->> 'granted')::boolean is not true or (r ->> 'replayed')::boolean
     or (r ->> 'gem_balance')::integer <> 380 then
    raise exception '[FAIL] ほかの人の番号に引きずられた: %', r;
  end if;
  -- 引数なしの形は残っていない（番号なしで呼べる入口を残さない）。
  if to_regprocedure('public.fn_buy_premium_egg()') is not null then
    raise exception '[FAIL] 引数なしの fn_buy_premium_egg が残っている';
  end if;
  raise notice '=== 6. ジェム交換（不足は不可 / 120 引く / 同じ番号は1回ぶん / 満杯は引かない / 値段0は不可）PASS ===';
end $$;

-- ----------------------------------------------------------------------------
-- 7. 加入判定（is_premium かつ 期限が未来）と保管上限
-- ----------------------------------------------------------------------------
do $$
declare
  u_on   uuid := '00000000-0000-0000-0000-00000000c061';
  u_exp  uuid := '00000000-0000-0000-0000-00000000c062';
  u_none uuid := '00000000-0000-0000-0000-00000000c063';
  u_rev  uuid := '00000000-0000-0000-0000-00000000c064';
  i integer;
  v_moved boolean;
  e1 uuid;
begin
  perform pg_temp.t_user(u_on);
  perform pg_temp.t_premium(u_on, true, now() + interval '1 day');
  perform pg_temp.t_user(u_exp);
  perform pg_temp.t_premium(u_exp, true, now() - interval '1 minute');
  perform pg_temp.t_user(u_none);
  perform pg_temp.t_user(u_rev);
  perform pg_temp.t_premium(u_rev, true, null);
  if public.fn_is_premium_active(u_on) is not true
     or public.fn_is_premium_active(u_exp) is not false
     or public.fn_is_premium_active(u_none) is not false
     or public.fn_is_premium_active(u_rev) is not true then
    raise exception '[FAIL] fn_is_premium_active の判定が想定と違う';
  end if;

  -- 加入中: 21 個目が入る。
  for i in 1..21 loop
    perform pg_temp.t_egg(u_on, 'storage', null, false);
  end loop;
  if (select count(*) from public.eggs where user_id = u_on and location = 'storage') <> 21 then
    raise exception '[FAIL] 加入中なのに保管庫が 20 で止まった';
  end if;
  -- 期限切れ: 20 個で止まる（0010 は is_premium だけを見ていたので 200 のままだった）。
  for i in 1..21 loop
    perform pg_temp.t_egg(u_exp, 'storage', null, false);
  end loop;
  if (select count(*) from public.eggs where user_id = u_exp and location = 'storage') <> 20 then
    raise exception '[FAIL] 期限切れなのに保管庫が 20 を超えた: %',
      (select count(*) from public.eggs where user_id = u_exp and location = 'storage');
  end if;
  -- 期限切れ・満杯の人が育成枠の卵を保管庫へ移すと storage_full（アプリが案内できる）。
  e1 := pg_temp.t_egg(u_exp, 'incubating', 1, true);
  v_moved := true;
  begin
    update public.eggs set location = 'storage', slot_index = null, is_active = false where id = e1;
  exception when others then
    if sqlerrm like '%storage_full%' then v_moved := false; else raise; end if;
  end;
  if v_moved then
    raise exception '[FAIL] 期限切れ・満杯なのに保管庫へ移せた';
  end if;
  perform set_config('request.jwt.claim.sub', u_exp::text, false);
  if (public.fn_egg_supply_status() -> 'storage' ->> 'limit')::integer <> 20
     or (public.fn_egg_supply_status() -> 'storage' ->> 'count')::integer <> 20 then
    raise exception '[FAIL] 状態が返す保管上限・個数が想定と違う';
  end if;
  perform set_config('request.jwt.claim.sub', u_on::text, false);
  if (public.fn_egg_supply_status() -> 'storage' ->> 'limit')::integer <> 200 then
    raise exception '[FAIL] 加入中の保管上限が 200 でない';
  end if;
  raise notice '=== 7. 加入判定（期限切れは未加入 / 保管上限 20・200）PASS ===';
end $$;

-- ----------------------------------------------------------------------------
-- 8. 卵のレア度の抽選（egg_drop_distribution を実際に使う）
-- ----------------------------------------------------------------------------
do $$
declare
  v_n integer;
  c_normal integer; c_rare integer; c_epic integer; c_legend integer;
  v_saved jsonb;
begin
  -- プレミアム: ノーマルは出ない。レア40 / エピック45 / レジェンド15。
  v_n := 20000;
  select count(*) filter (where r = 'normal'), count(*) filter (where r = 'rare'),
         count(*) filter (where r = 'epic'),   count(*) filter (where r = 'legend')
    into c_normal, c_rare, c_epic, c_legend
    from (select public.fn_roll_egg_rarity('premium') as r from generate_series(1, v_n)) t;
  if c_normal <> 0 then
    raise exception '[FAIL] プレミアムの抽選でノーマルが出た: %', c_normal;
  end if;
  if abs(c_rare::numeric / v_n - 0.40) > 0.02 or abs(c_epic::numeric / v_n - 0.45) > 0.02
     or abs(c_legend::numeric / v_n - 0.15) > 0.02 then
    raise exception '[FAIL] プレミアムの抽選が 40/45/15 から外れている: % / % / %', c_rare, c_epic, c_legend;
  end if;

  -- ふつう: ノーマル78 / レア18 / エピック3.5 / レジェンド0.5。
  v_n := 40000;
  select count(*) filter (where r = 'normal'), count(*) filter (where r = 'rare'),
         count(*) filter (where r = 'epic'),   count(*) filter (where r = 'legend')
    into c_normal, c_rare, c_epic, c_legend
    from (select public.fn_roll_egg_rarity('standard') as r from generate_series(1, v_n)) t;
  if abs(c_normal::numeric / v_n - 0.78) > 0.02 or abs(c_rare::numeric / v_n - 0.18) > 0.02
     or abs(c_epic::numeric / v_n - 0.035) > 0.008 or abs(c_legend::numeric / v_n - 0.005) > 0.004 then
    raise exception '[FAIL] ふつうの抽選が 78/18/3.5/0.5 から外れている: % / % / % / %',
      c_normal, c_rare, c_epic, c_legend;
  end if;

  -- 設定に無い表・重みが全部 0 のときは、いちばん低いレア度へ倒す。
  if public.fn_roll_egg_rarity('no_such_table') <> 'normal' then
    raise exception '[FAIL] 設定に無い表でノーマルに倒れない';
  end if;
  select value into v_saved from public.app_config where key = 'egg_drop_distribution';
  update public.app_config
     set value = jsonb_set(v_saved, '{premium}', '{"normal":0,"rare":0,"epic":0,"legend":0}'::jsonb)
   where key = 'egg_drop_distribution';
  if public.fn_roll_egg_rarity('premium') <> 'rare' then
    update public.app_config set value = v_saved where key = 'egg_drop_distribution';
    raise exception '[FAIL] 重みが全部 0 のプレミアムがレアに倒れない';
  end if;
  -- 合計が 1 でなくても重みの比で引く（余りが全部レジェンドにならない）。
  update public.app_config
     set value = jsonb_set(v_saved, '{premium}', '{"normal":0,"rare":1,"epic":1,"legend":0}'::jsonb)
   where key = 'egg_drop_distribution';
  v_n := 4000;
  select count(*) filter (where r = 'rare'), count(*) filter (where r = 'epic'),
         count(*) filter (where r in ('normal', 'legend'))
    into c_rare, c_epic, c_legend
    from (select public.fn_roll_egg_rarity('premium') as r from generate_series(1, v_n)) t;
  update public.app_config set value = v_saved where key = 'egg_drop_distribution';
  if c_legend <> 0 or abs(c_rare::numeric / v_n - 0.5) > 0.06 then
    raise exception '[FAIL] 合計が 1 でない重みを比で引いていない: rare % / epic % / その他 %',
      c_rare, c_epic, c_legend;
  end if;
  if public.cfg('egg_drop_distribution') is distinct from v_saved then
    raise exception '[FAIL] テストが抽選表を元に戻せていない';
  end if;
  raise notice '=== 8. 卵のレア度の抽選（プレミアムはノーマルなし / 分布 / 設定の誤りに強い）PASS ===';
end $$;

-- ----------------------------------------------------------------------------
-- 9. 初回ボーナス: 空いている枠方式・卵1個だけに入る
-- ----------------------------------------------------------------------------
do $$
declare
  u_slot uuid := '00000000-0000-0000-0000-00000000c071';
  u_act  uuid := '00000000-0000-0000-0000-00000000c072';
  e_other uuid; e1 uuid; e2 uuid; e3 uuid;
  r jsonb;
  e public.eggs;
begin
  -- 枠1に、メインでない卵（報酬やスタンプで届いた卵）が入っている人の初日。
  -- 0018 までは枠1へ固定で作ろうとして一意制約に当たり、受け取りごと落ちた。
  perform pg_temp.t_user(u_slot);
  e_other := pg_temp.t_egg(u_slot, 'incubating', 1, false, 0, 'quest');
  r := public.fn_claim_warmup(1);
  if (r ->> 'granted')::integer <> 300 or r ->> 'mode' <> 'day1' then
    raise exception '[FAIL] 枠1が埋まっていても初日の 300pt を受け取れるはず: %', r;
  end if;
  if not (r ?& array['claimed', 'day', 'granted', 'egg_id', 'egg_applied', 'balance_after', 'mode', 'already_claimed']) then
    raise exception '[FAIL] 初回ボーナスの戻り値から既存のキーが消えた: %', r;
  end if;
  select * into e from public.eggs where id = (r ->> 'egg_id')::uuid;
  if e.acquired_source <> 'starter' or e.location <> 'incubating' or e.slot_index <> 2
     or e.is_active is not true or e.growth_points <> 300 then
    raise exception '[FAIL] 最初の卵は 空いている枠2・メイン・300pt のはず: % % % %',
      e.location, e.slot_index, e.is_active, e.growth_points;
  end if;
  if (select growth_points from public.eggs where id = e_other) <> 0 then
    raise exception '[FAIL] 初回ボーナスがほかの卵にも入った';
  end if;

  -- 初回ボーナス卵が孵化済みの人の2日目（200pt）: メインの卵1個だけに入る。
  perform pg_temp.t_user(u_act);
  perform pg_temp.t_egg(u_act, 'hatched', null, false, 0, 'starter');
  e1 := pg_temp.t_egg(u_act, 'incubating', 1, false, 10, 'quest');
  e2 := pg_temp.t_egg(u_act, 'incubating', 2, true, 20, 'quest');
  e3 := pg_temp.t_egg(u_act, 'incubating', 3, false, 30, 'quest');
  r := public.fn_claim_warmup(2);
  if (r ->> 'granted')::integer <> 200 or r ->> 'mode' <> 'active' then
    raise exception '[FAIL] 前提: 2日目が 200（active）でない: %', r;
  end if;
  if (select growth_points from public.eggs where id = e2) <> 220
     or (select growth_points from public.eggs where id = e1) <> 10
     or (select growth_points from public.eggs where id = e3) <> 30 then
    raise exception '[FAIL] 初回ボーナスはメインの卵1個だけに入るはず: % / % / %',
      (select growth_points from public.eggs where id = e1),
      (select growth_points from public.eggs where id = e2),
      (select growth_points from public.eggs where id = e3);
  end if;
  raise notice '=== 9. 初回ボーナス（枠1が埋まっていても受け取れる / 卵1個だけ）PASS ===';
end $$;

-- ----------------------------------------------------------------------------
-- 10. premium_since / premium_ended_at の管理（entitlements のトリガー）
--     決まり: たまご便の時計は、加入していた時間だけを数える。
-- ----------------------------------------------------------------------------
do $$
declare
  u  uuid := '00000000-0000-0000-0000-00000000c081';
  u2 uuid := '00000000-0000-0000-0000-00000000c082';
  v_old timestamptz := now() - interval '200 hours';
  v timestamptz;
  s jsonb;
  i integer;
begin
  perform pg_temp.t_user(u);
  -- 未加入の行: 入らない。
  perform pg_temp.t_premium(u, false, null);
  if (select premium_since from public.entitlements where user_id = u) is not null
     or (select premium_ended_at from public.entitlements where user_id = u) is not null then
    raise exception '[FAIL] 未加入の行に premium_since / premium_ended_at が入った';
  end if;
  -- 加入: 今の時刻。
  perform pg_temp.t_premium(u, true, now() + interval '30 days');
  if (select premium_since from public.entitlements where user_id = u) is distinct from now()
     or (select premium_ended_at from public.entitlements where user_id = u) is not null then
    raise exception '[FAIL] 加入で premium_since が入っていない';
  end if;
  -- 続いている加入の更新（期限が延びるだけ）: 引き継ぐ。
  update public.entitlements set premium_since = v_old where user_id = u;
  perform pg_temp.t_premium(u, true, now() + interval '60 days');
  if (select premium_since from public.entitlements where user_id = u) is distinct from v_old then
    raise exception '[FAIL] 更新で premium_since が変わった';
  end if;

  -- (A) 期限で切れた（失効の通知は来ていない）あと、遅れて更新が届いた:
  --     切れてからの 10 時間は数えない。切れた時点でたまっていた 190 時間を引き継ぐ。
  perform pg_temp.t_expire_naturally(u, now() - interval '10 hours');
  perform pg_temp.t_premium(u, true, now() + interval '30 days');
  select premium_since into v from public.entitlements where user_id = u;
  if v is distinct from now() - interval '190 hours'
     or (select premium_ended_at from public.entitlements where user_id = u) is not null then
    raise exception '[FAIL] 遅れて届いた更新: 時計が「たまっていた190時間ぶん手前」でない: %', v;
  end if;
  --     たまご便: 190 時間 = 2個と46時間（はじめての1個は別）。次は 26 時間後。
  s := public.fn_premium_egg_state(u);
  if (s ->> 'due')::integer <> 2 or (s ->> 'pending')::integer <> 3
     or (s ->> 'next_at')::timestamptz <> now() + interval '26 hours' then
    raise exception '[FAIL] 遅れて届いた更新のあとのたまご便が想定と違う: %', s;
  end if;

  -- (B) 期限で切れたあとに失効の通知が来た: 終わった時刻は「前の期限」（通知の時刻ではない）。
  perform pg_temp.t_expire_naturally(u, now() - interval '30 hours');   -- たまっていたのは 160 時間
  perform pg_temp.t_premium(u, false, now() - interval '30 hours');
  if (select premium_ended_at from public.entitlements where user_id = u)
       is distinct from now() - interval '30 hours'
     or (select premium_since from public.entitlements where user_id = u)
       is distinct from now() - interval '190 hours' then
    raise exception '[FAIL] 失効の通知: 終わった時刻が前の期限でない／premium_since が動いた';
  end if;
  --     外れているあいだに別の通知で行が書き直されても、終わった時刻は動かない。
  update public.entitlements set last_synced_at = now() where user_id = u;
  perform pg_temp.t_premium(u, false, null);
  if (select premium_ended_at from public.entitlements where user_id = u)
       is distinct from now() - interval '30 hours' then
    raise exception '[FAIL] 外れている行の書き直しで、終わった時刻が動いた';
  end if;
  if (public.fn_premium_egg_state(u) ->> 'active')::boolean
     or (public.fn_premium_egg_state(u) ->> 'pending')::integer <> 0 then
    raise exception '[FAIL] 外れているのに受け取れる状態になっている';
  end if;
  perform pg_temp.t_premium(u, true, now() + interval '30 days');
  select premium_since into v from public.entitlements where user_id = u;
  if v is distinct from now() - interval '160 hours' then
    raise exception '[FAIL] 失効の通知のあとの入り直し: たまっていた160時間ぶんになっていない: %', v;
  end if;

  -- (C) 期限より前に外された（期限は未来のまま）: 終わった時刻は「外された時刻」。
  --     期限が未来でも、外れていた時間は数えない。
  perform pg_temp.t_premium(u, false, now() + interval '20 days');
  if (select premium_ended_at from public.entitlements where user_id = u) is distinct from now() then
    raise exception '[FAIL] 期限より前に外したのに、終わった時刻が今になっていない';
  end if;
  --     「外されたのは 50 時間前」の形にそろえる（加入 210 時間前 → 外れた時点で 160 時間）。
  update public.entitlements
     set premium_since = now() - interval '210 hours',
         premium_ended_at = now() - interval '50 hours'
   where user_id = u;
  perform pg_temp.t_premium(u, true, now() + interval '30 days');
  select premium_since into v from public.entitlements where user_id = u;
  if v is distinct from now() - interval '160 hours' then
    raise exception '[FAIL] 期限が未来のまま外れていた50時間を数えてしまった: %', v;
  end if;

  -- (C2) 加入中の行に、期限が過去の「外す通知」が届いた: 終わった時刻は「受け取った今」。
  --      通知の期限は使わない（順序が入れ替わって届いた古い通知で、たまっていたぶんを失わせない）。
  perform pg_temp.t_premium(u, false, now() - interval '2 hours');
  if (select premium_ended_at from public.entitlements where user_id = u) is distinct from now() then
    raise exception '[FAIL] 加入中の行を外したとき、終わった時刻が「受け取った今」でない: %',
      (select premium_ended_at from public.entitlements where user_id = u);
  end if;
  perform pg_temp.t_premium(u, true, now() + interval '30 days');
  select premium_since into v from public.entitlements where user_id = u;
  if v is distinct from now() - interval '160 hours' then
    raise exception '[FAIL] 外す通知のあとの入り直しで、たまっていたぶんが変わった: %', v;
  end if;

  -- (D) 受け取ったあとに外れて入り直す: 数えるのは「最後に届けた時刻」から外れた時刻まで。
  --     最後に届けたのは 16 時間前・期限で切れたのは 6 時間前 → たまっていたのは 10 時間。
  update public.profiles
     set premium_egg_last_at = now() - interval '16 hours', premium_first_egg_at = now()
   where id = u;
  perform pg_temp.t_expire_naturally(u, now() - interval '6 hours');
  perform pg_temp.t_premium(u, true, now() + interval '30 days');
  select premium_since into v from public.entitlements where user_id = u;
  s := public.fn_premium_egg_state(u);
  if v is distinct from now() - interval '10 hours'
     or (s ->> 'pending')::integer <> 0
     or (s ->> 'next_at')::timestamptz <> now() + interval '62 hours' then
    raise exception '[FAIL] 受け取ったあとの入り直しが想定と違う: % / %', v, s;
  end if;

  -- (E) 何か月も離れてから入り直しても同じ（区切りの時間は無い）: たまっていた 10 時間だけ。
  update public.profiles set premium_egg_last_at = null where id = u;
  update public.entitlements set premium_since = now() - interval '2010 hours' where user_id = u;
  perform pg_temp.t_expire_naturally(u, now() - interval '2000 hours');
  perform pg_temp.t_premium(u, true, now() + interval '30 days');
  select premium_since into v from public.entitlements where user_id = u;
  if v is distinct from now() - interval '10 hours' then
    raise exception '[FAIL] 長く離れたあとの入り直しで、離れていた時間を数えた／たまっていたぶんが消えた: %', v;
  end if;

  -- (F) 外れる → 入り直す を繰り返しても、時計は進まない（増えない）。
  --     ※ このブロックの中では now() が動かないので、ここで見ているのは「回数を重ねても
  --       増えない」ことだけ。「外れていた時間を数えない」は (A)(B)(C)(D)(E) と 5 番で見ている。
  for i in 1..3 loop
    perform pg_temp.t_premium(u, false, now() + interval '30 days');
    perform pg_temp.t_premium(u, true, now() + interval '30 days');
  end loop;
  select premium_since into v from public.entitlements where user_id = u;
  if v is distinct from now() - interval '10 hours' then
    raise exception '[FAIL] 外れる→入り直す の繰り返しで時計が動いた: %', v;
  end if;

  -- (G) 前の加入の記録が無い行（0020 より前に外れていた行）: 入り直しは今から数える。
  perform pg_temp.t_user(u2);
  perform pg_temp.t_premium(u2, false, now() - interval '500 hours');
  if (select premium_since from public.entitlements where user_id = u2) is not null
     or (select premium_ended_at from public.entitlements where user_id = u2) is not null then
    raise exception '[FAIL] 加入していない行を新しく作ったのに値が入った';
  end if;
  perform pg_temp.t_premium(u2, true, now() + interval '30 days');
  if (select premium_since from public.entitlements where user_id = u2) is distinct from now() then
    raise exception '[FAIL] 前の加入の記録が無い行の入り直しが、今から数えていない';
  end if;
  perform pg_temp.t_user(u);

  -- (H) 期限なしの加入（審査用）: 行が書き直されても引き継ぐ。
  update public.entitlements set premium_since = v_old, expires_at = null where user_id = u;
  update public.entitlements set last_synced_at = now() where user_id = u;
  if (select premium_since from public.entitlements where user_id = u) is distinct from v_old then
    raise exception '[FAIL] 期限なしの加入で premium_since が変わった';
  end if;

  -- (I) 購入を別の ID へ移された（TRANSFER）: Webhook は移した元を外すときに premium_since も消す。
  --     外れた行に書いた null は、そのまま残る（トリガーは加入中でない行の premium_since を触らない）。
  update public.entitlements
     set is_premium = false, expires_at = now(), premium_since = null, last_synced_at = now()
   where user_id = u;
  if (select premium_since from public.entitlements where user_id = u) is not null then
    raise exception '[FAIL] 移した元を外したのに premium_since が残った';
  end if;
  --     移し戻されても、続きにはしない＝今の時刻から数え直す（たまっていたぶんは引き継がない）。
  update public.profiles set premium_egg_last_at = v_old where id = u;
  perform pg_temp.t_premium(u, true, now() + interval '30 days');
  if (select premium_since from public.entitlements where user_id = u) is distinct from now() then
    raise exception '[FAIL] 移し戻しで premium_since が数え直されていない';
  end if;
  --     たまご便は、戻ってきた時刻から数える（離れていたあいだのぶんは無い）。
  if (public.fn_premium_egg_state(u) ->> 'due')::integer <> 0 then
    raise exception '[FAIL] 移し戻しの直後に、離れていたあいだのたまご便がたまっている: %',
      public.fn_premium_egg_state(u);
  end if;
  raise notice '=== 10. premium_since（加入で開始 / 更新は引き継ぐ / 外れていた時間は数えない / 入り直しは続きから / 移した元は引き継がない）PASS ===';
end $$;

-- 10b. 設定値の打ち間違いで止まらない（fn_cfg_field_int）
do $$
declare
  u uuid := '00000000-0000-0000-0000-00000000c083';
  v_stamp   jsonb := public.cfg('egg_stamp');
  v_premium jsonb := public.cfg('premium_egg');
  v_welcome jsonb := public.cfg('egg_welcome_fill');
  r jsonb;
begin
  if public.fn_cfg_field_int('{"a":7}'::jsonb, 'a', 3) <> 7
     or public.fn_cfg_field_int('{"a":7.6}'::jsonb, 'a', 3) <> 8
     or public.fn_cfg_field_int('{"a":"7"}'::jsonb, 'a', 3) <> 3
     or public.fn_cfg_field_int('{"a":null}'::jsonb, 'a', 3) <> 3
     or public.fn_cfg_field_int('{"b":7}'::jsonb, 'a', 3) <> 3
     or public.fn_cfg_field_int('"oops"'::jsonb, 'a', 3) <> 3
     or public.fn_cfg_field_int('[1,2]'::jsonb, 'a', 3) <> 3
     or public.fn_cfg_field_int(null, 'a', 3) <> 3
     or public.fn_cfg_field_int('{"a":99999999999999}'::jsonb, 'a', 3) <> 3 then
    raise exception '[FAIL] fn_cfg_field_int が想定と違う';
  end if;

  -- 数値を文字列で入れてしまっても、既定値で動く（例外で止まらない）。
  update public.app_config set value = '{"required":"3","bands":["great","good"]}'::jsonb where key = 'egg_stamp';
  update public.app_config set value = '"oops"'::jsonb where key = 'premium_egg';
  update public.app_config set value = '{"target":"3"}'::jsonb where key = 'egg_welcome_fill';
  perform pg_temp.t_user(u);
  r := public.fn_egg_stamp_progress(u, 'great');
  if (r ->> 'required')::integer <> 3 or (r ->> 'count')::integer <> 1 then
    raise exception '[FAIL] スタンプの設定が壊れているとき、既定値で動いていない: %', r;
  end if;
  -- アプリが読む状態（「たまごを手に入れる」）も、同じ既定値で返る（読み込みに失敗しない・
  -- 表示と実際の動きがずれない）。
  r := public.fn_egg_supply_status();
  if (r -> 'stamps' ->> 'required')::integer <> 3 or (r -> 'stamps' ->> 'count')::integer <> 1
     or (r -> 'stamps' ->> 'claimable')::boolean
     or (r -> 'premium' ->> 'interval_hours')::integer <> 72 then
    raise exception '[FAIL] 設定が壊れているとき、状態の取得が既定値で返っていない: %', r;
  end if;
  perform pg_temp.t_premium(u, true, now() + interval '30 days');
  r := public.fn_premium_egg_state(u);
  if (r ->> 'interval_hours')::integer <> 72 or (r ->> 'max_pending')::integer <> 5
     or (r ->> 'first_egg_points')::integer <> 300 or (r ->> 'pending')::integer <> 1 then
    raise exception '[FAIL] たまご便の設定が壊れているとき、既定値で動いていない: %', r;
  end if;
  perform pg_temp.t_egg(u, 'hatched', null, false);
  if public.fn_grant_welcome_eggs(u) <> 3 then
    raise exception '[FAIL] 最初の3個の設定が壊れているとき、既定値（3個）で動いていない';
  end if;

  update public.app_config set value = v_stamp   where key = 'egg_stamp';
  update public.app_config set value = v_premium where key = 'premium_egg';
  update public.app_config set value = v_welcome where key = 'egg_welcome_fill';
  raise notice '=== 10b. 設定値の打ち間違い（数値でない値は既定値で動く）PASS ===';
end $$;

-- ----------------------------------------------------------------------------
-- 11. 権限（内部関数・egg_grants・新しい列）
-- ----------------------------------------------------------------------------
do $$
declare
  v_fn text;
begin
  -- アプリが呼ぶ入口: authenticated だけ。
  foreach v_fn in array array[
    'public.fn_egg_supply_status()', 'public.fn_claim_stamp_egg()',
    'public.fn_claim_premium_eggs()', 'public.fn_buy_premium_egg(uuid)'] loop
    if not has_function_privilege('authenticated', v_fn, 'EXECUTE')
       or has_function_privilege('anon', v_fn, 'EXECUTE') then
      raise exception '[FAIL] % は authenticated だけが呼べるはず', v_fn;
    end if;
  end loop;
  -- 内部専用: どちらも呼べない（呼べると、スタンプや卵を好きなだけ作れる）。
  foreach v_fn in array array[
    'public.fn_is_premium_active(uuid)', 'public.fn_roll_egg_rarity(text)',
    'public.fn_grant_welcome_eggs(uuid)', 'public.fn_egg_stamp_progress(uuid, text)',
    'public.fn_premium_egg_state(uuid)', 'public.fn_entitlements_track_premium_since()',
    'public.fn_cfg_field_int(jsonb, text, integer)',
    'public.fn_apply_growth(uuid, integer, date, text)', 'public.fn_finalize_day(date)',
    'public.fn_place_new_egg(uuid, public.egg_rarity, text, integer)'] loop
    if has_function_privilege('authenticated', v_fn, 'EXECUTE')
       or has_function_privilege('anon', v_fn, 'EXECUTE') then
      raise exception '[FAIL] % は内部専用のはず（クライアントから呼べる）', v_fn;
    end if;
  end loop;
  -- egg_grants はクライアントから読めない・書けない。
  if has_table_privilege('authenticated', 'public.egg_grants', 'SELECT')
     or has_table_privilege('authenticated', 'public.egg_grants', 'INSERT')
     or has_table_privilege('authenticated', 'public.egg_grants', 'UPDATE')
     or has_table_privilege('authenticated', 'public.egg_grants', 'DELETE')
     or has_table_privilege('anon', 'public.egg_grants', 'SELECT') then
    raise exception '[FAIL] egg_grants にクライアントの権限が付いている';
  end if;
  if not (select relrowsecurity from pg_class where oid = 'public.egg_grants'::regclass) then
    raise exception '[FAIL] egg_grants の RLS が有効でない';
  end if;
  if has_sequence_privilege('authenticated', 'public.egg_grants_id_seq', 'USAGE')
     or has_sequence_privilege('anon', 'public.egg_grants_id_seq', 'USAGE') then
    raise exception '[FAIL] egg_grants の通し番号にクライアントの権限が付いている';
  end if;
  -- 提供割合のページが読む表は、ログイン中の人が読める（RLS も「だれでも読める」）。
  if not has_table_privilege('authenticated', 'public.drop_tables', 'SELECT')
     or not has_table_privilege('authenticated', 'public.app_config', 'SELECT') then
    raise exception '[FAIL] 提供割合の表（drop_tables / app_config）をクライアントが読めない';
  end if;
  if not exists (select 1 from pg_policies
                  where schemaname = 'public' and tablename = 'drop_tables' and cmd = 'SELECT')
     or not exists (select 1 from pg_policies
                     where schemaname = 'public' and tablename = 'app_config' and cmd = 'SELECT') then
    raise exception '[FAIL] 提供割合の表に、読み取りのポリシーが無い';
  end if;
  -- 新しい列はクライアントから書けない。
  if has_column_privilege('authenticated', 'public.profiles', 'egg_stamps', 'UPDATE')
     or has_column_privilege('authenticated', 'public.profiles', 'welcome_eggs_granted_at', 'UPDATE')
     or has_column_privilege('authenticated', 'public.profiles', 'premium_egg_last_at', 'UPDATE')
     or has_column_privilege('authenticated', 'public.profiles', 'premium_first_egg_at', 'UPDATE') then
    raise exception '[FAIL] 新しい列をクライアントから書ける';
  end if;
  -- entitlements（premium_since を含む）は、RLS が有効で、書き込みのポリシーが無い
  -- ＝クライアントは自分の行を読めるだけ（0001 から変えていない）。
  if not (select relrowsecurity from pg_class where oid = 'public.entitlements'::regclass)
     or exists (select 1 from pg_policies
                 where schemaname = 'public' and tablename = 'entitlements'
                   and cmd in ('INSERT', 'UPDATE', 'DELETE', 'ALL')) then
    raise exception '[FAIL] entitlements にクライアントが書けるポリシーがある';
  end if;
  raise notice '=== 11. 権限（入口は authenticated だけ / 内部関数・egg_grants・新しい列は閉じている）PASS ===';
end $$;

-- ----------------------------------------------------------------------------
-- 12. 既存 RPC の戻り値（公開中の 1.3.0 が読むキーが残っている）
-- ----------------------------------------------------------------------------
do $$
declare
  u  uuid := '00000000-0000-0000-0000-00000000c091';
  u2 uuid := '00000000-0000-0000-0000-00000000c092';
  r jsonb;
begin
  perform pg_temp.t_user(u);
  perform public.fn_set_usual_minutes(120);
  perform pg_temp.t_egg(u, 'incubating', 1, true, 0);
  r := public.fn_submit_and_finalize_day(pg_temp.t_target(), 50, '{"com.x":50}'::jsonb, 'exact-minutes', true);
  if not (r ?& array['finalized', 'points_awarded', 'base_points', 'multiplier', 'baseline_minutes',
                     'reduced_minutes', 'capped', 'stage', 'streak_after', 'egg_applied',
                     'already_finalized', 'band', 'is_measured', 'usual_minutes',
                     'usual_minutes_source', 'today_minutes']) then
    raise exception '[FAIL] 確定の戻り値から既存のキーが消えた: %', r;
  end if;
  if not (r -> 'egg_applied' ?& array['applied_to', 'egg_id', 'growth_after']) then
    raise exception '[FAIL] egg_applied から既存のキーが消えた: %', r -> 'egg_applied';
  end if;
  if not (r ?& array['egg_stamps', 'welcome_eggs'])
     or not (r -> 'egg_stamps' ?& array['count', 'required', 'egg_granted']) then
    raise exception '[FAIL] 確定の戻り値に新しいキーが無い: %', r;
  end if;

  perform pg_temp.t_user(u2);
  r := public.fn_ensure_first_egg();
  if not (r ?& array['granted', 'reason', 'egg_id', 'rarity', 'is_first_ever']) then
    raise exception '[FAIL] 卵の保証の戻り値から既存のキーが消えた: %', r;
  end if;
  r := public.fn_ensure_first_egg();
  if (r ->> 'granted')::boolean or r ->> 'reason' <> 'already_has_egg'
     or not (r ?& array['granted', 'reason', 'egg_id', 'rarity', 'is_first_ever']) then
    raise exception '[FAIL] 卵がある人の卵の保証が今までどおりでない: %', r;
  end if;

  r := public.fn_egg_supply_status();
  if not (r ?& array['stamps', 'premium', 'gems', 'welcome', 'storage'])
     or not (r -> 'stamps' ?& array['count', 'required', 'claimable'])
     or not (r -> 'premium' ?& array['active', 'pending', 'first_pending', 'next_at',
                                      'interval_hours', 'max_pending', 'first_egg_points'])
     or not (r -> 'gems' ?& array['balance', 'egg_cost'])
     or not (r -> 'storage' ?& array['count', 'limit']) then
    raise exception '[FAIL] 状態の戻り値の形が想定と違う: %', r;
  end if;
  raise notice '=== 12. 戻り値の形（1.3.0 が読むキーは残り、新しいキーは足しただけ）PASS ===';
end $$;

-- ----------------------------------------------------------------------------
-- 13. スタンプの手順の失敗（fn_finalize_day の例外の扱い）
-- ----------------------------------------------------------------------------
-- スタンプの関数を「必ず失敗する」ものに差し替えて確かめる。DDL もトランザクションの中なので、
-- 最後の rollback で元の定義に戻る（ここで作ったユーザーも残らない）。
begin;

create or replace function public.fn_egg_stamp_progress(p_uid uuid, p_band text)
returns jsonb
language plpgsql
as $$
begin
  if current_setting('moffy_test.stamp_fail', true) = 'transient' then
    raise exception 'simulated lock timeout' using errcode = '55P03';   -- lock_not_available
  end if;
  raise exception 'simulated bug';
end $$;

do $$
declare
  u1 uuid := '00000000-0000-0000-0000-00000000c101';
  u2 uuid := '00000000-0000-0000-0000-00000000c102';
  e  uuid;
  r  jsonb;
  v_raised boolean := false;
begin
  -- 一時的な失敗: 握らない。確定ごと失敗する（＝何も確定しない。やり直せば pt もスタンプも付く）。
  perform pg_temp.t_user(u1);
  e := pg_temp.t_egg(u1, 'incubating', 1, true, 0);
  perform set_config('moffy_test.stamp_fail', 'transient', false);
  begin
    r := public.fn_submit_and_finalize_day(pg_temp.t_target(), 50, '{"com.x":50}'::jsonb, 'exact-minutes', true);
  exception when lock_not_available then
    v_raised := true;
  end;
  if not v_raised then
    raise exception '[FAIL] スタンプの一時的な失敗が握りつぶされた（その日のスタンプが二度と付かない）: %', r;
  end if;
  if (select growth_points from public.eggs where id = e) <> 0
     or exists (select 1 from public.point_ledger where user_id = u1) then
    raise exception '[FAIL] 確定が失敗したのに pt が残っている';
  end if;

  -- それ以外の失敗: 確定そのものは落とさない（pt と卵の加点は済む。スタンプは null）。
  perform pg_temp.t_user(u2);
  e := pg_temp.t_egg(u2, 'incubating', 1, true, 0);
  perform set_config('moffy_test.stamp_fail', 'bug', false);
  r := public.fn_submit_and_finalize_day(pg_temp.t_target(), 50, '{"com.x":50}'::jsonb, 'exact-minutes', true);
  if (r ->> 'finalized')::boolean is not true
     or (select growth_points from public.eggs where id = e) <= 0
     or r -> 'egg_stamps' is distinct from 'null'::jsonb then
    raise exception '[FAIL] スタンプの失敗で確定が落ちた／戻り値が想定と違う: %', r;
  end if;
  raise notice '=== 13. スタンプの手順の失敗（一時的な失敗は確定ごとやり直し / それ以外は確定を落とさない）PASS ===';
end $$;

rollback;

-- 元の定義に戻っていること（差し替えたままだと、このあとの検査が全部ずれる）。
do $$
begin
  if position('egg_stamp' in (select prosrc from pg_proc
                               where oid = 'public.fn_egg_stamp_progress(uuid, text)'::regprocedure)) = 0 then
    raise exception '[FAIL] fn_egg_stamp_progress が元の定義に戻っていない';
  end if;
end $$;

-- ----------------------------------------------------------------------------
-- 14. 卵を置けない・置く途中で失敗したとき（「最初の3個」の持ち越し / たまご便の例外の扱い）
-- ----------------------------------------------------------------------------
-- 卵を置く関数を、テスト用のもの（置ける数を絞れる・一意制約の失敗を起こせる）に差し替える。
-- 13 と同じく、最後の rollback で元の定義に戻る。
begin;

create or replace function public.fn_place_new_egg(
  p_uid    uuid,
  p_rarity public.egg_rarity,
  p_source text,
  p_growth integer default 0)
returns uuid
language plpgsql
as $$
declare
  v_mode text := coalesce(current_setting('moffy_test.place_mode', true), '');
  v_left integer;
  v_id   uuid;
begin
  if v_mode = 'unique' then
    raise exception 'simulated slot conflict' using errcode = '23505', constraint = 'uq_eggs_slot';
  end if;
  if v_mode = 'limited' then
    v_left := current_setting('moffy_test.place_left')::integer;
    if v_left <= 0 then
      return null;   -- 置き場所が無い
    end if;
    perform set_config('moffy_test.place_left', (v_left - 1)::text, false);
  end if;
  insert into public.eggs(user_id, rarity, growth_points, location, acquired_source)
  values (p_uid, p_rarity, greatest(coalesce(p_growth, 0), 0), 'storage', p_source)
  returning id into v_id;
  return v_id;
end $$;

do $$
declare
  u1 uuid := '00000000-0000-0000-0000-00000000c111';
  u2 uuid := '00000000-0000-0000-0000-00000000c112';
  u3 uuid := '00000000-0000-0000-0000-00000000c113';
  n  integer;
  r  jsonb;
  v_raised boolean := false;
begin
  -- (1) 最初の3個: 1個置いたところで置けなくなった → 「配った」ことにしない。
  perform pg_temp.t_user(u1);
  perform pg_temp.t_egg(u1, 'hatched', null, false);
  perform set_config('moffy_test.place_mode', 'limited', false);
  perform set_config('moffy_test.place_left', '1', false);
  n := public.fn_grant_welcome_eggs(u1);
  if n <> 1
     or (select welcome_eggs_granted_at from public.profiles where id = u1) is not null
     or (select count(*) from public.egg_grants where user_id = u1 and source = 'welcome') <> 1 then
    raise exception '[FAIL] 置けなかったぶんがあるのに「配った」印が付いた／記録が1個ぶんでない: %', n;
  end if;
  --     置けるようになった: 続きの2個だけ（通算3個）。印が付く。
  perform set_config('moffy_test.place_mode', '', false);
  n := public.fn_grant_welcome_eggs(u1);
  if n <> 2
     or (select welcome_eggs_granted_at from public.profiles where id = u1) is null
     or pg_temp.t_unhatched(u1) <> 3
     or (select array_agg(grant_key order by grant_key) from public.egg_grants
          where user_id = u1 and source = 'welcome')
        is distinct from array[u1::text || ':welcome:1', u1::text || ':welcome:2', u1::text || ':welcome:3'] then
    raise exception '[FAIL] 持ち越した「最初の3個」の続きが届いていない: % / 未孵化 %', n, pg_temp.t_unhatched(u1);
  end if;
  if public.fn_grant_welcome_eggs(u1) <> 0 then
    raise exception '[FAIL] 配り終えたあとにもう一度配った';
  end if;

  -- (2) 持ち越しているあいだに卵が減っても、通算で3個を超えない。
  perform pg_temp.t_user(u3);
  perform pg_temp.t_egg(u3, 'hatched', null, false);
  perform set_config('moffy_test.place_mode', 'limited', false);
  perform set_config('moffy_test.place_left', '1', false);
  n := public.fn_grant_welcome_eggs(u3);
  --     置けた1個が無くなった（孵化済みへの書き換えは fn_hatch_egg 専管なので、ここでは行を消す。
  --     配った記録は残る＝通算の数は減らない）。
  delete from public.eggs where user_id = u3 and location = 'storage';
  perform set_config('moffy_test.place_mode', '', false);
  n := n + public.fn_grant_welcome_eggs(u3);
  if n <> 3
     or (select count(*) from public.egg_grants where user_id = u3 and source = 'welcome') <> 3
     or (select welcome_eggs_granted_at from public.profiles where id = u3) is null then
    raise exception '[FAIL] 持ち越しのあいだに卵が減ったとき、通算3個になっていない: %', n;
  end if;

  -- (3) たまご便: 卵を置く途中の一意制約の失敗は「届け済み」と読まない。受け取りごと失敗し、
  --     印も時計も進まない（やり直せば届く）。
  perform pg_temp.t_user(u2);
  perform pg_temp.t_premium(u2, true, now() + interval '30 days', now() - interval '80 hours');
  perform set_config('moffy_test.place_mode', 'unique', false);
  begin
    r := public.fn_claim_premium_eggs();
  exception when unique_violation then
    v_raised := true;
  end;
  if not v_raised then
    raise exception '[FAIL] 卵を置く途中の失敗が「届け済み」として握りつぶされた: %', r;
  end if;
  if (select premium_first_egg_at from public.profiles where id = u2) is not null
     or (select premium_egg_last_at from public.profiles where id = u2) is not null
     or exists (select 1 from public.egg_grants where user_id = u2)
     or exists (select 1 from public.eggs where user_id = u2) then
    raise exception '[FAIL] 受け取りが失敗したのに、印・時計・記録が残っている';
  end if;
  perform set_config('moffy_test.place_mode', '', false);
  r := public.fn_claim_premium_eggs();
  if (r ->> 'granted')::integer <> 2 or (r ->> 'first_egg')::boolean is not true then
    raise exception '[FAIL] やり直しで届いていない: %', r;
  end if;
  raise notice '=== 14. 置けない・置く途中の失敗（最初の3個は持ち越して続きから / たまご便は握らない）PASS ===';
end $$;

rollback;

-- 元の定義に戻っていること。
do $$
begin
  if position('generate_series' in (select prosrc from pg_proc
       where oid = 'public.fn_place_new_egg(uuid, public.egg_rarity, text, integer)'::regprocedure)) = 0 then
    raise exception '[FAIL] fn_place_new_egg が元の定義に戻っていない';
  end if;
end $$;

\echo '================ egg_economy_check.sql 完了（すべて PASS）================'
