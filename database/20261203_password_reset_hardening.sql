-- 2026-12-03 비밀번호 재설정 경로 정리
-- 1) reset_own_password 제거
--    학번·이름·전화번호만으로 비번을 바꾸는 함수. 2026-08-02 EXECUTE 회수로 막아 두었지만
--    정의가 남아 있으면 GRANT 한 줄로 전 회원 계정 탈취 경로가 되살아난다.
-- 2) reset_user_password (관리자 초기화) 보강
--    - 고정 '12345678' 대신 무작위 임시 비밀번호를 만들어 호출한 관리자에게 한 번만 돌려준다 (로그에는 남기지 않음)
--    - 대상 회원의 기존 세션(리프레시 토큰)을 끊는다 — 탈취 의심으로 초기화해도 남아 있던 세션이 계속 쓰이지 않도록
--    - 오류 원문(SQLERRM)을 사용자에게 내보내지 않는다
--    - 실행 권한: admin 판정은 함수 안에서, anon/PUBLIC EXECUTE 회수

DROP FUNCTION IF EXISTS public.reset_own_password(text, text, text, text);

CREATE OR REPLACE FUNCTION public.reset_user_password(target_user_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'extensions'
AS $function$
DECLARE
    v_operator_id UUID := auth.uid();
    v_target_email text;
    -- 헷갈리는 글자(0/O, 1/l/I) 제외
    v_alphabet constant text := 'abcdefghjkmnpqrstuvwxyz23456789';
    v_bytes bytea;
    v_temp text := '';
    i int;
BEGIN
    -- 1. 권한: admin 만 (executive 제외)
    IF v_operator_id IS NULL OR NOT EXISTS (
        SELECT 1 FROM public.user_roles
        WHERE user_id = v_operator_id AND role_key = 'admin'
    ) THEN
        INSERT INTO public.logs (game_id, user_id, action_type, details)
        VALUES (NULL, v_operator_id, 'SECURITY_ALERT', jsonb_build_object('error', 'Unauthorized password reset attempt', 'target_user_id', target_user_id));
        RETURN jsonb_build_object('success', false, 'message', '접근 권한이 없습니다.');
    END IF;

    -- 2. 대상 확인
    SELECT email INTO v_target_email FROM auth.users WHERE id = target_user_id;
    IF v_target_email IS NULL THEN
        RETURN jsonb_build_object('success', false, 'message', '존재하지 않는 사용자입니다.');
    END IF;

    -- 3. 무작위 임시 비밀번호 10자
    v_bytes := extensions.gen_random_bytes(10);
    FOR i IN 0..9 LOOP
        v_temp := v_temp || substr(v_alphabet, (get_byte(v_bytes, i) % length(v_alphabet)) + 1, 1);
    END LOOP;

    UPDATE auth.users
    SET encrypted_password = extensions.crypt(v_temp, extensions.gen_salt('bf')),
        updated_at = now()
    WHERE id = target_user_id;

    -- 4. 기존 세션 종료 (refresh_tokens 는 session_id FK 로 함께 지워진다)
    DELETE FROM auth.sessions WHERE user_id = target_user_id;

    -- 5. 로그 (임시 비밀번호는 기록하지 않음)
    INSERT INTO public.logs (game_id, user_id, action_type, details)
    VALUES (
        NULL,
        v_operator_id,
        'ADMIN_RESET_PW',
        jsonb_build_object(
            'target_user_id', target_user_id,
            'description', '임시 비밀번호로 초기화하고 기존 세션을 종료함'
        )
    );

    RETURN jsonb_build_object(
        'success', true,
        'temp_password', v_temp,
        'message', '임시 비밀번호로 초기화되었습니다.'
    );
EXCEPTION WHEN OTHERS THEN
    RAISE WARNING 'reset_user_password failed: %', SQLERRM;
    RETURN jsonb_build_object('success', false, 'message', '비밀번호 초기화 중 오류가 발생했습니다.');
END;
$function$;

REVOKE EXECUTE ON FUNCTION public.reset_user_password(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.reset_user_password(uuid) TO authenticated;
