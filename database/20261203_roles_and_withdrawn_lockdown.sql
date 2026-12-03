-- 2026-12-03 권한 경계·탈퇴 계정 정리
--
-- 1) 운영진(executive)의 관리자 자가 승격 차단
--    is_admin() 은 admin 과 executive 를 모두 통과시킨다. 그래서
--    (a) admin_update_user_roles RPC 로, (b) user_roles 테이블 직접 INSERT 로
--    운영진이 자기나 남에게 admin 을 줄 수 있었다. 비밀번호 초기화(admin 전용)와 경계가 어긋남.
--    - 테이블 직접 쓰기는 앱 어디서도 쓰지 않는다(전부 SECURITY DEFINER RPC) → authenticated 쓰기 GRANT 회수,
--      FOR ALL 정책 2개를 관리자 읽기 전용 정책 하나로 교체
--    - RPC: admin 이 아닌 호출자는 특권 역할(admin·executive·kiosk)을 주거나 빼지 못하고,
--      특권 역할을 가진 회원의 역할은 건드리지 못한다. 역할 변경은 logs 에 ROLE_CHANGE 로 남긴다.
--
-- 2) 탈퇴 계정 로그인 차단
--    withdraw_user() 는 profiles 를 지우지만 auth.users 는 남겨 로그인 자체는 됐다.
--    또 예전 방식(status='withdrawn')으로 남은 계정은 이메일이 그대로라 회원으로 완전히 로그인됐다.
--    → 기존 3건 banned_until 설정, withdraw_user 도 탈퇴 시 함께 차단.
--    (같은 학번 재가입은 이전에도 auth.users 이메일이 남아 불가능했다 — 변화 없음)

-- ── 1. user_roles 직접 쓰기 회수 ─────────────────────────────
REVOKE INSERT, UPDATE, DELETE, TRUNCATE, TRIGGER, REFERENCES ON public.user_roles FROM authenticated;

DROP POLICY IF EXISTS "Admin Manage Roles" ON public.user_roles;
DROP POLICY IF EXISTS "Admins can do everything on user_roles" ON public.user_roles;
CREATE POLICY "Admins read all roles" ON public.user_roles
  AS PERMISSIVE
  FOR SELECT
  TO authenticated
  USING (is_admin());

-- ── 2. admin_update_user_roles 권한 경계 ──────────────────────
CREATE OR REPLACE FUNCTION public.admin_update_user_roles(p_user_id uuid, p_role_keys text[])
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_operator uuid := auth.uid();
    v_is_super boolean;
    v_privileged constant text[] := ARRAY['admin', 'executive', 'kiosk'];
    v_before text[];
    v_after text[] := COALESCE(p_role_keys, ARRAY[]::text[]);
BEGIN
    IF NOT public.is_admin() THEN
        RETURN jsonb_build_object('success', false, 'message', '관리자 권한이 필요합니다.');
    END IF;

    IF p_user_id IS NULL THEN
        RETURN jsonb_build_object('success', false, 'message', '대상 사용자가 지정되지 않았습니다.');
    END IF;

    v_is_super := EXISTS (SELECT 1 FROM public.user_roles WHERE user_id = v_operator AND role_key = 'admin');

    SELECT COALESCE(array_agg(role_key ORDER BY role_key), ARRAY[]::text[])
      INTO v_before FROM public.user_roles WHERE user_id = p_user_id;

    -- 운영진(admin 아님)은 특권 역할을 주거나 뺄 수 없고, 특권 역할을 가진 회원은 건드릴 수 없다
    IF NOT v_is_super AND (v_before && v_privileged OR v_after && v_privileged) THEN
        INSERT INTO public.logs (user_id, action_type, details)
        VALUES (v_operator, 'SECURITY_ALERT', jsonb_build_object(
            'error', 'Non-admin privileged role change attempt',
            'target_user_id', p_user_id, 'before', v_before, 'requested', v_after));
        RETURN jsonb_build_object('success', false, 'message', '관리자·운영진·키오스크 역할은 관리자(admin)만 바꿀 수 있습니다.');
    END IF;

    DELETE FROM public.user_roles WHERE user_id = p_user_id;

    IF array_length(v_after, 1) > 0 THEN
        INSERT INTO public.user_roles (user_id, role_key)
        SELECT p_user_id, unnest(v_after);
        -- 존재하지 않는 role_key는 FK 제약으로 전체 롤백됨 (기존 역할 보존)
    END IF;

    INSERT INTO public.logs (user_id, action_type, details)
    VALUES (v_operator, 'ROLE_CHANGE', jsonb_build_object(
        'target_user_id', p_user_id, 'before', v_before, 'after', v_after));

    RETURN jsonb_build_object('success', true, 'message', '역할이 수정되었습니다.');
EXCEPTION WHEN foreign_key_violation THEN
    RETURN jsonb_build_object('success', false, 'message', '존재하지 않는 역할이 포함되어 있습니다.');
END;
$function$;

REVOKE EXECUTE ON FUNCTION public.admin_update_user_roles(uuid, text[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_update_user_roles(uuid, text[]) TO authenticated;

-- ── 3. withdraw_user: 탈퇴 시 로그인 차단 ─────────────────────
CREATE OR REPLACE FUNCTION public.withdraw_user(p_user_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE v_penalty INTEGER;
BEGIN
    IF auth.uid() != p_user_id THEN RETURN jsonb_build_object('success', false, 'message', '권한이 없습니다.'); END IF;
    IF EXISTS (SELECT 1 FROM public.rentals WHERE user_id = p_user_id AND returned_at IS NULL) THEN RETURN jsonb_build_object('success', false, 'message', '반납하지 않은 게임이 있습니다.'); END IF;

    SELECT penalty INTO v_penalty FROM public.profiles WHERE id = p_user_id;
    IF v_penalty > 0 THEN RETURN jsonb_build_object('success', false, 'message', '미정산 패널티가 있습니다.'); END IF;
    DELETE FROM public.point_transactions WHERE user_id = p_user_id;
    DELETE FROM public.user_roles WHERE user_id = p_user_id;
    UPDATE public.reviews SET user_id = NULL, author_name = '탈퇴 회원' WHERE user_id = p_user_id;
    UPDATE public.rentals SET user_id = NULL, renter_name = '탈퇴 회원' WHERE user_id = p_user_id;
    DELETE FROM public.profiles WHERE id = p_user_id;
    -- 계정 자체는 남기되 로그인·토큰 갱신을 막는다
    UPDATE auth.users SET banned_until = '9999-12-31'::timestamptz WHERE id = p_user_id;
    DELETE FROM auth.sessions WHERE user_id = p_user_id;
    RETURN jsonb_build_object('success', true);
END;
$function$;

REVOKE EXECUTE ON FUNCTION public.withdraw_user(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.withdraw_user(uuid) TO authenticated;

-- ── 4. 이미 탈퇴한 계정 3건 차단 ──────────────────────────────
-- (a) 프로필 없이 남은 학교 메일 계정(역할 보유 계정 제외), (b) 예전 방식 status='withdrawn'
-- 외부 메일·미로그인 고아 계정(alexcat@naver.com)은 출처를 몰라 건드리지 않음
UPDATE auth.users u SET banned_until = '9999-12-31'::timestamptz
WHERE (banned_until IS NULL OR banned_until < now())
  AND (
    (u.email LIKE '%@handong.ac.kr'
     AND NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = u.id)
     AND NOT EXISTS (SELECT 1 FROM public.user_roles r WHERE r.user_id = u.id))
    OR EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = u.id AND p.status = 'withdrawn')
  );
DELETE FROM auth.sessions s USING public.profiles p
WHERE p.id = s.user_id AND p.status = 'withdrawn';
