-- ============================================================================
-- 0020_applied.sql — 0020（たまごの配り方とプレミアム）が正しく当たっているかの検査
-- ----------------------------------------------------------------------------
-- **読むだけ**（SELECT と raise のみ。何も書かない）。本番にも流す。
--
-- 使われ方:
--   * .github/workflows/db-apply-0020.yml … 0020 を当てた**同じトランザクションの中**で流す。
--     ここが落ちれば適用ごとロールバックされる（COMMIT してから検査して「赤いのに
--     反映済み」になるのを避ける）。
--   * .github/workflows/db-sql-test.yml … CI の PostgreSQL に 0001〜 を当てたあとに流す
--     （この検査そのものが正しい DB で通ることを PR の段階で確かめる）。
--
-- 期待と違えば raise exception で落ちる。
-- ops.snap_0020_*（ロールバックの材料）は、適用ワークフローが作ったときだけ検査する
-- （CI には ops スキーマが無い）。
--
-- 数字の検査について:
--   課金画面と提供割合のページは「プレミアムたまごから SSR 7.4%（約7.6倍）」と書く。
--   この数字は app_config.egg_drop_distribution と drop_tables の掛け算で決まるので、
--   本番の値がアプリの定数（lib/core/constants/egg_supply.dart）と同じであることを
--   ここで確かめる。ずれていたら適用を止める（表示と実際が食い違ったまま出さない）。
-- ============================================================================
do $$
declare
  v_fail int := 0;
  v_src  text;
  v      jsonb;
  v_fn   text;
  v_ssr_premium  numeric;
  v_ssr_standard numeric;
begin
  -- ============ 列・テーブル ============
  if (select count(*) from information_schema.columns
       where table_schema = 'public' and table_name = 'profiles'
         and column_name in ('egg_stamps', 'welcome_eggs_granted_at',
                             'premium_egg_last_at', 'premium_first_egg_at')) <> 4 then
    raise warning '[FAIL] profiles に 0020 の列（egg_stamps ほか）がそろっていない';
    v_fail := v_fail + 1;
  end if;
  if not exists (select 1 from information_schema.columns
                  where table_schema = 'public' and table_name = 'entitlements'
                    and column_name = 'premium_since') then
    raise warning '[FAIL] entitlements.premium_since が無い';
    v_fail := v_fail + 1;
  elsif exists (select 1 from public.entitlements
                 where is_premium and (expires_at is null or expires_at > now())
                   and premium_since is null) then
    raise warning '[FAIL] 加入中なのに premium_since が空の行がある（たまご便の時計が始まらない）';
    v_fail := v_fail + 1;
  end if;
  if not exists (select 1 from information_schema.columns
                  where table_schema = 'public' and table_name = 'entitlements'
                    and column_name = 'premium_ended_at') then
    raise warning '[FAIL] entitlements.premium_ended_at が無い（入り直しのとき、たまっていた時間を出せない）';
    v_fail := v_fail + 1;
  end if;
  if to_regclass('public.egg_grants') is null then
    raise warning '[FAIL] egg_grants が無い';
    v_fail := v_fail + 1;
  else
    if not (select relrowsecurity from pg_class where oid = 'public.egg_grants'::regclass) then
      raise warning '[FAIL] egg_grants の RLS が有効でない';
      v_fail := v_fail + 1;
    end if;
    if has_table_privilege('authenticated', 'public.egg_grants', 'select')
       or has_table_privilege('authenticated', 'public.egg_grants', 'insert')
       or has_table_privilege('anon', 'public.egg_grants', 'select') then
      raise warning '[FAIL] クライアントが egg_grants を読める／書ける';
      v_fail := v_fail + 1;
    end if;
    if has_sequence_privilege('authenticated', 'public.egg_grants_id_seq', 'usage')
       or has_sequence_privilege('anon', 'public.egg_grants_id_seq', 'usage') then
      raise warning '[FAIL] クライアントが egg_grants の通し番号を進められる';
      v_fail := v_fail + 1;
    end if;
  end if;
  -- 提供割合のページ（アプリ 1.4.0）が読む表は、ログイン中の人が読める。
  if not has_table_privilege('authenticated', 'public.drop_tables', 'select')
     or not has_table_privilege('authenticated', 'public.app_config', 'select') then
    raise warning '[FAIL] 提供割合の表（drop_tables / app_config）をクライアントが読めない';
    v_fail := v_fail + 1;
  end if;
  if has_column_privilege('authenticated', 'public.profiles', 'egg_stamps', 'update')
     or has_column_privilege('authenticated', 'public.profiles', 'premium_egg_last_at', 'update')
     or has_column_privilege('authenticated', 'public.profiles', 'premium_first_egg_at', 'update')
     or has_column_privilege('authenticated', 'public.profiles', 'welcome_eggs_granted_at', 'update') then
    raise warning '[FAIL] クライアントが profiles の 0020 の列を書ける（スタンプや卵を作れる）';
    v_fail := v_fail + 1;
  end if;

  -- ============ 設定 ============
  if coalesce(public.cfg('egg_growth_mode') #>> '{}', '') not in ('all_slots', 'active_only') then
    raise warning '[FAIL] egg_growth_mode が all_slots / active_only でない: %', public.cfg('egg_growth_mode');
    v_fail := v_fail + 1;
  end if;
  v := public.cfg('egg_welcome_fill');
  if v is null or (v ->> 'target')::integer is distinct from 3 then
    raise warning '[FAIL] egg_welcome_fill.target が 3 でない: %', v;
    v_fail := v_fail + 1;
  end if;
  v := public.cfg('egg_stamp');
  if v is null or (v ->> 'required')::integer is distinct from 3
     or v -> 'bands' is distinct from '["great","good"]'::jsonb then
    raise warning '[FAIL] egg_stamp が 3個・◎○ でない: %', v;
    v_fail := v_fail + 1;
  end if;
  v := public.cfg('premium_egg');
  if v is null or (v ->> 'interval_hours')::integer is distinct from 72
     or (v ->> 'max_pending')::integer is distinct from 5
     or (v ->> 'first_egg_points')::integer is distinct from 300 then
    raise warning '[FAIL] premium_egg が 72時間・5個・300pt でない: %', v;
    v_fail := v_fail + 1;
  end if;
  if public.cfg_int('gem_egg_cost', -1) <> 120 then
    raise warning '[FAIL] gem_egg_cost が 120 でない';
    v_fail := v_fail + 1;
  end if;

  -- ============ 抽選表と、画面に書く数字 ============
  v := public.cfg('egg_drop_distribution');
  if v -> 'standard' is distinct from '{"normal":0.78,"rare":0.18,"epic":0.035,"legend":0.005}'::jsonb
     or v -> 'premium' is distinct from '{"normal":0,"rare":0.40,"epic":0.45,"legend":0.15}'::jsonb then
    raise warning '[FAIL] egg_drop_distribution の standard / premium がアプリの定数と違う: % / %',
      v -> 'standard', v -> 'premium';
    v_fail := v_fail + 1;
  end if;
  if (select distribution from public.drop_tables where egg_rarity = 'normal')
       is distinct from '{"common":0.80,"rare":0.17,"sr":0.027,"ssr":0.003}'::jsonb
     or (select distribution from public.drop_tables where egg_rarity = 'rare')
       is distinct from '{"common":0.55,"rare":0.35,"sr":0.08,"ssr":0.02}'::jsonb
     or (select distribution from public.drop_tables where egg_rarity = 'epic')
       is distinct from '{"common":0.25,"rare":0.45,"sr":0.22,"ssr":0.08}'::jsonb
     or (select distribution from public.drop_tables where egg_rarity = 'legend')
       is distinct from '{"common":0.05,"rare":0.35,"sr":0.40,"ssr":0.20}'::jsonb then
    raise warning '[FAIL] drop_tables（孵化の抽選）がアプリの定数と違う';
    v_fail := v_fail + 1;
  end if;
  select sum((e.value)::text::numeric * (d.distribution ->> 'ssr')::numeric)
    into v_ssr_premium
    from jsonb_each(v -> 'premium') e
    join public.drop_tables d on d.egg_rarity::text = e.key;
  select sum((e.value)::text::numeric * (d.distribution ->> 'ssr')::numeric)
    into v_ssr_standard
    from jsonb_each(v -> 'standard') e
    join public.drop_tables d on d.egg_rarity::text = e.key;
  if round(coalesce(v_ssr_premium, -1), 4) <> 0.0740
     or round(coalesce(v_ssr_standard, -1), 5) <> 0.00974 then
    raise warning '[FAIL] SSR の確率が 7.4%% / 0.974%% でない（課金画面の数字と食い違う）: % / %',
      v_ssr_premium, v_ssr_standard;
    v_fail := v_fail + 1;
  end if;

  -- ============ 既存関数（置換が入っている / 前の版の要点が消えていない / 権限） ============
  v_src := coalesce((select prosrc from pg_proc
                      where oid = to_regprocedure('public.fn_apply_growth(uuid, integer, date, text)')), '');
  if v_src not like '%egg_growth_mode%' or v_src not like '%slot_index between 1 and 3%' then
    raise warning '[FAIL] fn_apply_growth が枠番号つきの卵すべてに加点していない';
    v_fail := v_fail + 1;
  end if;
  if v_src not like '%p_source_key%' or v_src not like '%already_applied%' then
    raise warning '[FAIL] fn_apply_growth から 0016 の冪等キーが消えた';
    v_fail := v_fail + 1;
  end if;
  if has_function_privilege('authenticated', 'public.fn_apply_growth(uuid, integer, date, text)', 'execute')
     or has_function_privilege('anon', 'public.fn_apply_growth(uuid, integer, date, text)', 'execute') then
    raise warning '[FAIL] クライアントが fn_apply_growth を直接実行できる';
    v_fail := v_fail + 1;
  end if;

  v_src := coalesce((select prosrc from pg_proc where oid = to_regprocedure('public.fn_finalize_day(date)')), '');
  if v_src not like '%fn_egg_stamp_progress%' or v_src not like '%fn_grant_welcome_eggs%' then
    raise warning '[FAIL] fn_finalize_day にスタンプ／最初の3個が入っていない';
    v_fail := v_fail + 1;
  end if;
  if v_src not like '%daily_bands%' or v_src not like '%v_is_measured is not true%' then
    raise warning '[FAIL] fn_finalize_day から 0018 の評価制・計測なしの扱いが消えた';
    v_fail := v_fail + 1;
  end if;
  if has_function_privilege('authenticated', 'public.fn_finalize_day(date)', 'execute')
     or has_function_privilege('anon', 'public.fn_finalize_day(date)', 'execute') then
    raise warning '[FAIL] クライアントが fn_finalize_day を直接実行できる（過去日を確定できる）';
    v_fail := v_fail + 1;
  end if;

  v_src := coalesce((select prosrc from pg_proc where oid = to_regprocedure('public.fn_claim_warmup(integer)')), '');
  if v_src not like '%fn_place_new_egg%' then
    raise warning '[FAIL] fn_claim_warmup が最初の卵を空いている枠へ置いていない';
    v_fail := v_fail + 1;
  end if;
  if v_src not like '%v_warmup_total%' then
    raise warning '[FAIL] fn_claim_warmup から 0018 の生涯上限が消えた';
    v_fail := v_fail + 1;
  end if;

  v_src := coalesce((select prosrc from pg_proc where oid = to_regprocedure('public.fn_hatch_egg(uuid)')), '');
  if v_src not like '%fn_grant_welcome_eggs%' or v_src not like '%set is_active = true%' then
    raise warning '[FAIL] fn_hatch_egg にメインの切り替え／最初の3個が入っていない';
    v_fail := v_fail + 1;
  end if;
  if v_src not like '%already_hatched%' or v_src not like '%growth_points = 0%' then
    raise warning '[FAIL] fn_hatch_egg から 0005 の再孵化防止が消えた';
    v_fail := v_fail + 1;
  end if;

  v_src := coalesce((select prosrc from pg_proc where oid = to_regprocedure('public.fn_ensure_first_egg()')), '');
  if v_src not like '%fn_grant_welcome_eggs%' then
    raise warning '[FAIL] fn_ensure_first_egg に最初の3個が入っていない';
    v_fail := v_fail + 1;
  end if;

  v_src := coalesce((select prosrc from pg_proc where oid = to_regprocedure('public.fn_eggs_enforce_storage_cap()')), '');
  if v_src not like '%fn_is_premium_active%' then
    raise warning '[FAIL] 保管上限の判定が期限を見ていない（fn_is_premium_active を使っていない）';
    v_fail := v_fail + 1;
  end if;

  -- ジェム交換は「番号つき」の形だけ（番号なしで呼べる入口を残さない）。
  if to_regprocedure('public.fn_buy_premium_egg()') is not null then
    raise warning '[FAIL] 引数なしの fn_buy_premium_egg が残っている';
    v_fail := v_fail + 1;
  end if;

  -- アプリが呼ぶ入口（既存 3 本 + 新設 4 本）: authenticated=可 / anon=不可 / security definer。
  foreach v_fn in array array[
    'public.fn_claim_warmup(integer)', 'public.fn_hatch_egg(uuid)', 'public.fn_ensure_first_egg()',
    'public.fn_egg_supply_status()', 'public.fn_claim_stamp_egg()',
    'public.fn_claim_premium_eggs()', 'public.fn_buy_premium_egg(uuid)'] loop
    if to_regprocedure(v_fn) is null then
      raise warning '[FAIL] % が無い', v_fn;
      v_fail := v_fail + 1;
    elsif not has_function_privilege('authenticated', v_fn, 'execute')
       or has_function_privilege('anon', v_fn, 'execute')
       or not (select prosecdef from pg_proc where oid = to_regprocedure(v_fn)) then
      raise warning '[FAIL] % の権限が authenticated=可 / anon=不可 / security definer でない', v_fn;
      v_fail := v_fail + 1;
    end if;
  end loop;

  -- 内部専用（新設 7 本 + 0019 の置き場所）: 存在し、クライアントから呼べない。
  foreach v_fn in array array[
    'public.fn_is_premium_active(uuid)', 'public.fn_roll_egg_rarity(text)',
    'public.fn_grant_welcome_eggs(uuid)', 'public.fn_egg_stamp_progress(uuid, text)',
    'public.fn_premium_egg_state(uuid)', 'public.fn_entitlements_track_premium_since()',
    'public.fn_cfg_field_int(jsonb, text, integer)',
    'public.fn_place_new_egg(uuid, public.egg_rarity, text, integer)'] loop
    if to_regprocedure(v_fn) is null then
      raise warning '[FAIL] % が無い', v_fn;
      v_fail := v_fail + 1;
    elsif has_function_privilege('authenticated', v_fn, 'execute')
       or has_function_privilege('anon', v_fn, 'execute') then
      raise warning '[FAIL] クライアントが % を実行できる（内部専用のはず）', v_fn;
      v_fail := v_fail + 1;
    end if;
  end loop;

  -- ============ トリガー ============
  if not exists (select 1 from pg_trigger
                  where tgrelid = 'public.entitlements'::regclass
                    and tgname = 'trg_entitlements_premium_since' and not tgisinternal) then
    raise warning '[FAIL] trg_entitlements_premium_since が無い（加入の開始時刻が入らない）';
    v_fail := v_fail + 1;
  end if;
  if not exists (select 1 from pg_trigger
                  where tgrelid = 'public.eggs'::regclass
                    and tgname = 'trg_eggs_enforce_storage_cap' and not tgisinternal) then
    raise warning '[FAIL] trg_eggs_enforce_storage_cap が無い（保管上限が効かない）';
    v_fail := v_fail + 1;
  end if;

  -- ============ 戻すための材料（適用ワークフローが作ったときだけ） ============
  if to_regclass('ops.snap_0020_functions') is not null then
    if coalesce((select count(*) from ops.snap_0020_functions), 0) < 6 then
      raise warning '[FAIL] ops.snap_0020_functions に関数6本の定義が無い（ロールバックの材料が無い）';
      v_fail := v_fail + 1;
    end if;
  end if;

  if v_fail > 0 then
    raise exception '0020 の検査 失敗（% 件）', v_fail;
  end if;
  raise notice '=== 0020 の検査 PASS ===';
end $$;
