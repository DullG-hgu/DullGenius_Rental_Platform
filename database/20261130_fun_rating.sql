-- 2026-11-30 놀이터 「전략게임 평가실」 — spec_fun_records.md
-- 원칙: 테이블은 RLS 켜고 정책·GRANT 없음. 읽기·쓰기는 SECURITY DEFINER RPC 로만.

-- ── 테이블 ────────────────────────────────────────────────
CREATE TABLE public.fun_rating_scores (
  user_id     uuid    NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  game_id     integer NOT NULL REFERENCES public.games(id) ON DELETE CASCADE,
  control     smallint CHECK (control     BETWEEN 1 AND 5),
  downtime    smallint CHECK (downtime    BETWEEN 1 AND 5),
  autonomy    smallint CHECK (autonomy    BETWEEN 1 AND 5),
  interaction smallint CHECK (interaction BETWEEN 1 AND 5),
  intuition   smallint CHECK (intuition   BETWEEN 1 AND 5),
  design      smallint CHECK (design      BETWEEN 1 AND 5),
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, game_id),
  CONSTRAINT fun_rating_scores_any CHECK (num_nonnulls(control, downtime, autonomy, interaction, intuition, design) > 0)
);
CREATE INDEX fun_rating_scores_game_idx ON public.fun_rating_scores (game_id);

CREATE TABLE public.fun_rating_overrides (
  game_id    integer PRIMARY KEY REFERENCES public.games(id) ON DELETE CASCADE,
  mode       text NOT NULL CHECK (mode IN ('include', 'exclude')),
  note       text,
  updated_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.fun_rating_scores    ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.fun_rating_overrides ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.fun_rating_scores, public.fun_rating_overrides FROM PUBLIC, anon, authenticated;

-- 해봄 출처에 rating 추가
ALTER TABLE public.user_game_marks DROP CONSTRAINT user_game_marks_source_check;
ALTER TABLE public.user_game_marks ADD CONSTRAINT user_game_marks_source_check
  CHECK (source = ANY (ARRAY['worldcup', 'manual', 'backfill', 'tier', 'rating']));

-- ── 초기 분류 (2026-11-30 사용자 결정) ─────────────────────
INSERT INTO public.fun_rating_overrides (game_id, mode, note)
SELECT g.id, 'exclude', '전략게임 아님' FROM public.games g
WHERE g.name IN ('최종변론', '타임 스토리즈', '서스펙트 게임', '서스펙트 게임 : 리로드',
                 '트럼프 카드 카지노 칩 세트', '이스케이프 룸', '인코그니토',
                 '아컴 미스터리 : 광기로 물든 사건집', '언락 1', '언락 6', '사건의 재구성',
                 '아임 더 보스!', '갱스터스 딜레마')
ON CONFLICT (game_id) DO NOTHING;
INSERT INTO public.fun_rating_overrides (game_id, mode, note)
SELECT g.id, 'include', '명예 전략게임' FROM public.games g WHERE g.name = '스플렌더'
ON CONFLICT (game_id) DO NOTHING;

-- ── 대상 50개 ────────────────────────────────────────────
-- 명예(include)는 항상, 남은 칸은 웨이트 순. 제외(exclude)는 뺀다.
CREATE OR REPLACE FUNCTION public._fun_rating_pool()
 RETURNS TABLE(game_id integer, honor boolean)
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
  WITH base AS (
    SELECT g.id, g.difficulty, o.mode
    FROM public.games g
    LEFT JOIN public.fun_rating_overrides o ON o.game_id = g.id
    WHERE g.retired_at IS NULL AND g.base_game_id IS NULL
      AND ((g.category = '보드게임' AND g.difficulty IS NOT NULL) OR o.mode = 'include')
      AND o.mode IS DISTINCT FROM 'exclude'
  ), inc AS (
    SELECT id FROM base WHERE mode = 'include'
  ), rest AS (
    SELECT id FROM base WHERE mode IS NULL
    ORDER BY difficulty DESC, id
    LIMIT GREATEST(0, 50 - (SELECT count(*) FROM inc))
  )
  SELECT id, true FROM inc
  UNION ALL
  SELECT id, false FROM rest
$function$;

-- ── 보기 (비회원도) ──────────────────────────────────────
CREATE OR REPLACE FUNCTION public.fun_rating_board()
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  WITH pool AS (
    SELECT p.game_id, p.honor, g.name, g.difficulty, g.is_rentable
    FROM public._fun_rating_pool() p JOIN public.games g ON g.id = p.game_id
  ), s AS (
    SELECT r.* FROM public.fun_rating_scores r
    WHERE r.game_id IN (SELECT game_id FROM pool)
      AND NOT EXISTS (SELECT 1 FROM public.user_roles ur WHERE ur.user_id = r.user_id AND ur.role_key = 'tester')
  ), agg AS (
    SELECT game_id,
      count(control) n1, avg(control) a1, count(downtime) n2, avg(downtime) a2,
      count(autonomy) n3, avg(autonomy) a3, count(interaction) n4, avg(interaction) a4,
      count(intuition) n5, avg(intuition) a5, count(design) n6, avg(design) a6,
      count(*) n
    FROM s GROUP BY game_id
  )
  SELECT jsonb_build_object(
    'raters', (SELECT count(DISTINCT user_id) FROM s),
    'min_count', 3,
    'games', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'id', p.game_id, 'name', p.name, 'weight', p.difficulty,
        'rank', p.rk, 'rentable', COALESCE(p.is_rentable, true), 'honor', p.honor,
        'raters', COALESCE(a.n, 0),
        'n', jsonb_build_object('control', COALESCE(a.n1,0), 'downtime', COALESCE(a.n2,0), 'autonomy', COALESCE(a.n3,0),
                                'interaction', COALESCE(a.n4,0), 'intuition', COALESCE(a.n5,0), 'design', COALESCE(a.n6,0)),
        'avg', jsonb_build_object(
          'control',     CASE WHEN a.n1 >= 3 THEN round(a.a1, 2) END,
          'downtime',    CASE WHEN a.n2 >= 3 THEN round(a.a2, 2) END,
          'autonomy',    CASE WHEN a.n3 >= 3 THEN round(a.a3, 2) END,
          'interaction', CASE WHEN a.n4 >= 3 THEN round(a.a4, 2) END,
          'intuition',   CASE WHEN a.n5 >= 3 THEN round(a.a5, 2) END,
          'design',      CASE WHEN a.n6 >= 3 THEN round(a.a6, 2) END)
      ) ORDER BY p.rk)
      FROM (SELECT pool.*, row_number() OVER (ORDER BY difficulty DESC NULLS LAST, game_id) rk FROM pool) p
      LEFT JOIN agg a ON a.game_id = p.game_id
    ), '[]'::jsonb)
  )
$function$;

-- ── 내 평가 ──────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.fun_rating_my()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_uid uuid := auth.uid();
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION '로그인이 필요합니다.'; END IF;
  RETURN COALESCE((
    SELECT jsonb_object_agg(r.game_id::text, jsonb_build_object(
      'control', r.control, 'downtime', r.downtime, 'autonomy', r.autonomy,
      'interaction', r.interaction, 'intuition', r.intuition, 'design', r.design,
      'updated_at', r.updated_at))
    FROM public.fun_rating_scores r WHERE r.user_id = v_uid
  ), '{}'::jsonb);
END;
$function$;

-- ── 평가 지우기 ──────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.fun_rating_delete(p_game_id integer)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_uid uuid := auth.uid();
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION '로그인이 필요합니다.'; END IF;
  DELETE FROM public.fun_rating_scores WHERE user_id = v_uid AND game_id = p_game_id;
  DELETE FROM public.user_game_marks WHERE user_id = v_uid AND game_id = p_game_id AND source = 'rating';
  RETURN true;
END;
$function$;

-- ── 평가 저장 ────────────────────────────────────────────
-- p_scores: {"control":1~5|null, ...}. 모르는 키·범위 밖 값은 거부. 전부 null 이면 지우기와 같다.
CREATE OR REPLACE FUNCTION public.fun_rating_save(p_game_id integer, p_scores jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_uid  uuid := auth.uid();
  v_keys text[] := ARRAY['control', 'downtime', 'autonomy', 'interaction', 'intuition', 'design'];
  v_k    text;
  v_v    jsonb;
  v_row  public.fun_rating_scores%ROWTYPE;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION '로그인이 필요합니다.'; END IF;
  IF jsonb_typeof(p_scores) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION '평가 형식이 올바르지 않습니다.'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public._fun_rating_pool() p WHERE p.game_id = p_game_id) THEN
    RAISE EXCEPTION '평가 대상 게임이 아닙니다.';
  END IF;
  FOR v_k, v_v IN SELECT key, value FROM jsonb_each(p_scores) LOOP
    IF NOT (v_k = ANY (v_keys)) THEN RAISE EXCEPTION '알 수 없는 평가 항목입니다.'; END IF;
    IF jsonb_typeof(v_v) NOT IN ('null', 'number') THEN RAISE EXCEPTION '점수 형식이 올바르지 않습니다.'; END IF;
    IF jsonb_typeof(v_v) = 'number' AND (v_v::numeric NOT IN (1, 2, 3, 4, 5)) THEN
      RAISE EXCEPTION '점수는 1~5 사이여야 합니다.';
    END IF;
  END LOOP;

  IF NOT EXISTS (SELECT 1 FROM jsonb_each(p_scores) WHERE jsonb_typeof(value) = 'number') THEN
    PERFORM public.fun_rating_delete(p_game_id);
    RETURN jsonb_build_object('ok', true, 'mine', NULL);
  END IF;

  INSERT INTO public.fun_rating_scores AS r (user_id, game_id, control, downtime, autonomy, interaction, intuition, design)
  VALUES (v_uid, p_game_id,
    (p_scores ->> 'control')::smallint, (p_scores ->> 'downtime')::smallint, (p_scores ->> 'autonomy')::smallint,
    (p_scores ->> 'interaction')::smallint, (p_scores ->> 'intuition')::smallint, (p_scores ->> 'design')::smallint)
  ON CONFLICT (user_id, game_id) DO UPDATE SET
    control = EXCLUDED.control, downtime = EXCLUDED.downtime, autonomy = EXCLUDED.autonomy,
    interaction = EXCLUDED.interaction, intuition = EXCLUDED.intuition, design = EXCLUDED.design,
    updated_at = now()
  RETURNING * INTO v_row;

  -- 해봄: 이미 played 면 출처를 덮지 않는다. unplayed·없음은 played(rating) 로.
  INSERT INTO public.user_game_marks AS um (user_id, game_id, status, source)
  VALUES (v_uid, p_game_id, 'played', 'rating')
  ON CONFLICT (user_id, game_id) DO UPDATE
    SET status = 'played', source = 'rating', run_id = NULL, updated_at = now()
    WHERE um.status <> 'played';

  RETURN jsonb_build_object('ok', true, 'mine', jsonb_build_object(
    'control', v_row.control, 'downtime', v_row.downtime, 'autonomy', v_row.autonomy,
    'interaction', v_row.interaction, 'intuition', v_row.intuition, 'design', v_row.design,
    'updated_at', v_row.updated_at));
END;
$function$;

-- ── 관리자: 분류 ─────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.admin_get_rating_override(p_game_id integer)
 RETURNS text
 LANGUAGE plpgsql
 STABLE
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION '권한이 없습니다.'; END IF;
  RETURN (SELECT mode FROM public.fun_rating_overrides WHERE game_id = p_game_id);
END;
$function$;

-- p_mode: 'include' | 'exclude' | null(자동 — 행 삭제)
CREATE OR REPLACE FUNCTION public.admin_set_rating_override(p_game_id integer, p_mode text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION '권한이 없습니다.'; END IF;
  IF p_mode IS NULL THEN
    DELETE FROM public.fun_rating_overrides WHERE game_id = p_game_id;
    RETURN NULL;
  END IF;
  IF p_mode NOT IN ('include', 'exclude') THEN RAISE EXCEPTION '분류 값이 올바르지 않습니다.'; END IF;
  INSERT INTO public.fun_rating_overrides (game_id, mode, note)
  VALUES (p_game_id, p_mode, CASE p_mode WHEN 'include' THEN '명예 전략게임' ELSE '전략게임 아님' END)
  ON CONFLICT (game_id) DO UPDATE SET mode = EXCLUDED.mode, note = EXCLUDED.note, updated_at = now();
  RETURN p_mode;
END;
$function$;

-- ── 권한 ─────────────────────────────────────────────────
REVOKE ALL ON FUNCTION public._fun_rating_pool() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.fun_rating_board() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.fun_rating_my() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.fun_rating_save(integer, jsonb) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.fun_rating_delete(integer) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.admin_get_rating_override(integer) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.admin_set_rating_override(integer, text) FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.fun_rating_board() TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.fun_rating_my() TO authenticated;
GRANT EXECUTE ON FUNCTION public.fun_rating_save(integer, jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.fun_rating_delete(integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_get_rating_override(integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_set_rating_override(integer, text) TO authenticated;
