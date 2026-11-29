// src/api.js
import { supabase } from './lib/supabaseClient';
import { statusToKorean, koreanToStatus } from './constants'; // [NEW] STATUS enum 헬퍼 함수
import { calculateGameStatus } from './lib/gameStatus';
import { API_FIELDS } from './constants/fields';

/**
 * 전체 게임 목록을 가져옵니다.
 * [PERF] 서버 사이드 조인 RPC(get_games_with_rentals) 사용 — 1 RTT.
 * RPC 반환 형태: SETOF jsonb (각 row = game_columns || { rentals: [...] })
 *
 * @returns {Promise<Array>} 병합된 게임 정보 배열
 * @throws {Error} Supabase 조회 중 발생한 에러
 */
export const fetchGames = async () => {
  try {
    const { data, error } = await supabase.rpc('get_games_with_rentals');
    if (error) throw error;

    const rows = data || [];
    return rows.map(game => {
      const gameRentals = Array.isArray(game.rentals) ? game.rentals : [];
      const statusData = calculateGameStatus(game, gameRentals);
      // statusData.rentals = 만료된 찜이 걸러진 유효 기록만 (버튼 노출 조건과 상태 계산의 일관성 보장)
      return {
        ...game,
        ...statusData,
        // DB 의 available_count 원값 — 화면용 값은 위에서 다시 계산되므로, Realtime 이벤트와 비교할 땐 이걸 쓴다
        db_available_count: game.available_count
      };
    });
  } catch (e) {
    console.error("fetchGames 실패:", e);
    throw e;
  }
};

/**
 * 특정 게임 1개의 최신 상태를 서버에서 정확하게 재조회합니다.
 * 찜/취소 후 로컬 추정 대신 서버의 실제 대여 기록 기반으로 정확한 available_count를 반환합니다.
 *
 * @param {number} gameId - 게임 ID
 * @returns {Promise<Object|null>} 최신 게임 객체 또는 null
 */
export const fetchGameById = async (gameId) => {
  try {
    // [SECURITY] rentals 직접 조회 대신 마스킹 RPC 사용.
    // 비회원에게는 user_id/renter_name이 내려오지 않고, 본인 행·관리자만 채워진다.
    // 반환 형태는 get_games_with_rentals의 한 row와 동일 (game_columns || { rentals: [...] }).
    const { data, error } = await supabase.rpc('get_game_with_rentals', { p_game_id: gameId });
    if (error) throw error;
    if (!data) return null;

    const gameRentals = Array.isArray(data.rentals) ? data.rentals : [];
    const statusData = calculateGameStatus(data, gameRentals);
    return { ...data, ...statusData };
  } catch (e) {
    console.error("fetchGameById 실패:", e);
    throw e;
  }
};



/**
 * 게임을 즉시 대여 처리합니다. (회원 전용)
 * 
 * @param {number} gameId - 게임 ID
 * @param {string} userId - 사용자 UUID
 * @returns {Promise<Object>} RPC 결과 객체
 * @throws {Error} RPC 실행 중 발생한 에러
 */
export const rentGame = async (gameId, userId) => {
  const { data, error } = await supabase.rpc('rent_game', {
    p_game_id: gameId,
    p_user_id: userId,
    p_renter_name: null
  });
  if (error) throw error;
  return data;
};

/**
 * 게임을 찜(예약) 처리합니다.
 * 
 * @param {number} gameId - 게임 ID
 * @param {string} userId - 사용자 UUID
 * @returns {Promise<Object>} RPC 결과 객체
 * @throws {Error} RPC 실행 중 발생한 에러
 */
export const dibsGame = async (gameId, userId) => {
  const { data, error } = await supabase.rpc('dibs_game', {
    p_game_id: gameId,
    p_user_id: userId
  });
  if (error) throw error;
  return data;
};

/**
 * 찜(예약)을 취소합니다.
 * 
 * @param {number} gameId - 게임 ID
 * @param {string} userId - 사용자 UUID
 * @returns {Promise<Object>} RPC 결과 객체
 * @throws {Error} RPC 실행 중 발생한 에러
 */
export const cancelDibsGame = async (gameId, userId) => {
  const { data, error } = await supabase.rpc('cancel_dibs', {
    p_game_id: gameId,
    p_user_id: userId
  });
  if (error) throw error;
  return data;
};

/**
 * 특정 게임의 리뷰 목록을 가져오며, 중복된 리뷰를 필터링합니다.
 * 
 * @param {number} [gameId] - 필터링할 게임 ID (없으면 전체 조회)
 * @returns {Promise<Array>} 중복 제거된 리뷰 배열
 */
export const fetchReviews = async (gameId) => {
  // author_name이 reviews 테이블에 있으므로 그냥 가져오면 됨
  let query = supabase
    .from('reviews')
    .select('*')
    .order('created_at', { ascending: false });

  if (gameId) {
    query = query.eq('game_id', gameId);
  }

  const { data, error } = await query;

  if (error) {
    console.error("리뷰 로딩 실패:", error);
    throw error;
  }

  return dedupeReviews(data);
};

// [FIX] 서버 DB에 중복된 데이터가 있을 경우를 대비해, API 레벨에서 중복 제거
// (작성자 + 내용 + 게임ID)가 같으면 중복으로 간주하고 최신 것만 남김 (입력이 최신순이라는 전제)
const dedupeReviews = (data) => {
  const uniqueReviews = [];
  const seen = new Set();

  for (const review of data) {
    // 키 생성 (유니크 조건)
    const key = `${review.game_id} -${review.author_name || review.user_name} -${review.content} `;
    if (!seen.has(key)) {
      seen.add(key);
      uniqueReviews.push(review);
    }
  }

  return uniqueReviews;
};

/**
 * 내가 쓴 리뷰 목록 (마이페이지). reviews 는 공개 읽기라 user_id 로 거른다.
 *
 * @param {string} userId - auth 사용자 ID
 * @returns {Promise<Array>} 최신순, 중복 제거된 리뷰 배열
 */
export const fetchMyReviews = async (userId) => {
  const { data, error } = await supabase
    .from('reviews')
    .select('*')
    .eq('user_id', userId)
    .order('created_at', { ascending: false });
  if (error) throw error;
  return dedupeReviews(data);
};

/**
 * 새로운 리뷰를 작성합니다. (로그인 필수)
 * 
 * @param {Object} reviewData - 리뷰 데이터 { game_id, rating, comment, user_name }
 * @returns {Promise<Object>} 작성된 리뷰 데이터
 * @throws {Error} 로그인되지 않았거나 작성 실패 시
 */
export const addReview = async (reviewData) => {
  // reviewData: { game_id, rating, comment, user_name }
  // user_id는 Auth Policy가 처리하거나, 명시적으로 보내야 함. RLS에서 auth.uid()=user_id 체크하므로,
  // insert할 때 현재 세션 유저와 user_id가 일치해야 함.
  // 하지만 가장 확실한 건 supabase client가 세션을 물고 있으므로, user_id를 같이 보내주면 됨.

  // AuthContext 등에서 user.id를 받아왔다고 가정하고 호출해야 함.
  // 하지만 현재 api 호출부(GameDetail)는 user_id를 안 넘기고 있음.
  // GameDetail.js 수정 없이 해결하려면:
  // supabase.auth.getUser()로 여기서 확인? -> 가능하지만 느림.

  // GameDetail.js 구조 상 user object가 있음. 
  // 여기서는 Supabase Client가 있으므로, 굳이 인자로 안 받아도 내부적으로 auth.getUser() 가능.
  // 하지만 payload에 user_id가 없으면 RLS 에러 날 수 있으니 넣어주는 게 좋음.

  const { data: { user } } = await supabase.auth.getUser();
  if (!user) throw new Error("로그인이 필요합니다.");

  const { data, error } = await supabase
    .from('reviews')
    .insert([{
      game_id: reviewData.game_id,
      user_id: user.id,
      author_name: reviewData.user_name, // 닉네임
      rating: parseInt(reviewData.rating),
      content: reviewData.comment
    }])
    .select();

  if (error) throw error;
  return data;
};

/**
 * 리뷰를 삭제합니다. (RLS에 의해 본인 또는 관리자만 가능)
 * 
 * @param {string} reviewId - 리뷰 ID (UUID)
 * @returns {Promise<Object>} 성공 여부 객체 { status: "success" | "error" }
 */
export const deleteReview = async (reviewId) => {
  // password 검증 로직 제거 (Supabase Auth가 본인 확인)
  // 본인 글이면 삭제 가능 (RLS)

  const { error } = await supabase
    .from('reviews')
    .delete()
    .eq('review_id', reviewId);

  if (error) throw error;
};

/**
 * 리뷰를 수정합니다. (RLS에 의해 본인만 가능)
 *
 * @param {string} reviewId - 리뷰 ID (UUID)
 * @param {{ rating: number, content: string }} updatedData - 수정할 데이터
 * @returns {Promise<Object>} 성공 여부 객체 { status: "success" | "error" }
 */
export const updateReview = async (reviewId, updatedData) => {
  const { error } = await supabase
    .from('reviews')
    .update({
      rating: parseInt(updatedData.rating),
      content: updatedData.content,
    })
    .eq('review_id', reviewId);

  if (error) throw error;
};

// 비회원(anon)은 send_user_log·increment_view_count 실행 권한이 없다 (2026-09-02 anon 노출면 강화).
// 세션 없이 부르면 서버가 거절하고 콘솔에 401 만 남으므로 요청 자체를 보내지 않는다.
// getSession 은 저장된 세션만 읽는다 (네트워크 요청 없음). 키오스크 계정은 세션이 있어 그대로 기록된다.
const hasSignedInSession = async () => {
  try {
    const { data } = await supabase.auth.getSession();
    return Boolean(data?.session);
  } catch {
    return false;
  }
};

/**
 * 게임의 조회수를 1 증가시킵니다.
 * 
 * @param {number} gameId - 게임 ID
 */
export const increaseViewCount = async (gameId) => {
  if (!(await hasSignedInSession())) return;
  await supabase.rpc('increment_view_count', { p_game_id: gameId });
};

/**
 * 급상승 게임(최근 7일 집계) 목록을 가져옵니다.
 * RPC 실패는 호출자에게 전달하며 누적 조회수 순위로 대체하지 않습니다.
 * 
 * @returns {Promise<Array>} 트렌딩 게임 배열
 */
export const fetchTrending = async () => {
  // 실패나 빈 집계를 누적 조회수 순위로 바꾸지 않는다.
  // 모든 방문자에게 동일한 최근 7일 집계만 표시한다.
  const { data, error } = await supabase.rpc('get_trending_games');
  if (error) throw error;
  return data || [];
};

// [IMPROVED] 설정값 가져오기 (DB: app_config)
export const fetchConfig = async () => {
  const DEFAULT_KEY = 'recommendations';

  // 1. Supabase에서 설정 가져오기
  const { data, error } = await supabase
    .from('app_config')
    .select('value')
    .eq('key', DEFAULT_KEY)
    .maybeSingle();

  if (error) throw error;
  if (!data) {
    // 2. 없으면 기본값 반환 (DB에 없을 때)
    console.warn("설정 로드 실패 또는 없음, 기본값 사용:", error?.message);
    return [
      { label: "#입문\\n추천", value: "#입문", color: "#f1c40f", key: "default_1" },
      { label: "#파티\\n게임", value: "#파티", color: "#e67e22", key: "default_2" },
      { label: "#전략\\n게임", value: "#전략", color: "#e74c3c", "key": "default_3" },
      { label: "#2인\\n추천", value: "#2인", color: "#9b59b6", key: "default_4" }
    ];
  }

  // 3. DB에 있으면 그 값 반환
  // JSONB 컬럼이므로 자동으로 파싱된 객체/배열이 반환됨
  return data.value;
};

const DEFAULT_OFFICE_STATUS = { open: false, auto_close_at: null };
const DEFAULT_OFFICE_HOURS_CONFIG = {
    auto_close_hour: 21,
    auto_close_minute: 0,
    banner_icon: '🟢',
    banner_title: '무료 대여 진행 중!',
    banner_subtitle: '지금 방문하시면 게임을 대여할 수 있어요',
    banner_color: 'linear-gradient(135deg, #1a5c2a, #27ae60)'
};

// 무료 대여 안내 배너 상태 조회 (코드 이름은 office_status — 상시 운영 시간이 아니다. CLAUDE.md 「오피스아워」 참고)
export const fetchOfficeStatus = async () => {
  const { data, error } = await supabase
    .from('app_config')
    .select('value')
    .eq('key', 'office_status')
    .maybeSingle();
  if (error) throw error;
  return data?.value ?? { ...DEFAULT_OFFICE_STATUS };
};

// 홈 배너 설정 조회
export const fetchOfficeHoursConfig = async () => {
  const { data, error } = await supabase
    .from('app_config')
    .select('value')
    .eq('key', 'office_hours_config')
    .maybeSingle();
  if (error) throw error;
  return data?.value ?? { ...DEFAULT_OFFICE_HOURS_CONFIG };
};

// 출근 상태 + 홈 배너 설정을 한 번에 (홈 60초 폴링용 — 키마다 1건씩이던 것을 1건으로, 2026-10-10)
export const fetchOfficeInfo = async () => {
  const { data, error } = await supabase
    .from('app_config')
    .select('key, value')
    .in('key', ['office_status', 'office_hours_config']);
  if (error) throw error;
  const byKey = Object.fromEntries((data || []).map(row => [row.key, row.value]));
  return {
    status: byKey.office_status ?? { ...DEFAULT_OFFICE_STATUS },
    config: byKey.office_hours_config ?? { ...DEFAULT_OFFICE_HOURS_CONFIG },
  };
};

const parsePaymentCheck = (v) => {
  if (v === true || v === false) return v;
  if (typeof v === 'string') return v.toLowerCase() !== 'false';
  return true;
};

// [Admin] 회비 검사 상태 + 마지막으로 바꾼 시각 (관리자 요약 카드의 「무료 대여 켜진 지 N일」 알림용)
export const fetchPaymentCheckState = async () => {
  const { data, error } = await supabase
    .from('app_config')
    .select('value, updated_at')
    .eq('key', 'payment_check_enabled')
    .maybeSingle();
  if (error) throw error;
  return { enabled: parsePaymentCheck(data?.value), updatedAt: data?.updated_at ?? null };
};

// 회비 검사 활성화 여부 조회
export const fetchPaymentCheckEnabled = async () => {
  const { data } = await supabase
    .from('app_config')
    .select('value')
    .eq('key', 'payment_check_enabled')
    .single();
  // value 는 jsonb — 문자열 "true" 와 boolean true 둘 다 허용 (DB 함수 is_payment_check_enabled 와 동일 기준).
  // 행이 없거나 형식이 이상하면 DB 함수처럼 "검사 켜짐"(true)으로 본다 — 화면이 "꺼짐"으로 오표시되지 않게.
  return parsePaymentCheck(data?.value);
};

// 회비 입금 계좌 목록 (app_config.dues_account = [{ bank, number, holder }, ...]). 계좌가 여러 개일 수 있다.
// 저장소가 공개라 코드·마이그레이션에 값을 적지 않는다 — 관리자 화면(「무료 대여·회비」 탭)에서만 입력·수정한다.
// 번호가 빈 줄은 버린다. 하나도 없으면 빈 배열 (화면은 「운영진에게 문의」로 대신한다).
const normalizeDuesAccounts = (value) => {
  const list = Array.isArray(value) ? value : (value && typeof value === 'object' ? [value] : []);
  return list
    .map((v) => ({ bank: String(v?.bank ?? '').trim(), number: String(v?.number ?? '').trim(), holder: String(v?.holder ?? '').trim() }))
    .filter((v) => v.number);
};

export const fetchDuesAccounts = async () => {
  const { data, error } = await supabase
    .from('app_config')
    .select('value')
    .eq('key', 'dues_account')
    .maybeSingle();
  if (error) throw error;
  return normalizeDuesAccounts(data?.value);
};

// 부원 화면용: 낼 사람 본인에게만 계좌를 내려준다 (dues_my_accounts — 예전에 냈거나 입부 신청이 있는 미납 부원).
// app_config 의 dues_account 행은 관리자만 직접 읽는다. 위 fetchDuesAccounts 는 관리자 화면 전용이다.
export const fetchMyDuesAccounts = async () => {
  const { data, error } = await supabase.rpc('dues_my_accounts');
  if (error) throw error;
  return normalizeDuesAccounts(data);
};

// [Admin] 회비 입금 계좌 목록 저장
export const saveDuesAccounts = async (accounts) => {
  const value = normalizeDuesAccounts(accounts);
  const { error } = await supabase
    .from('app_config')
    .upsert({ key: 'dues_account', value }, { onConflict: 'key' });
  if (error) throw error;
  return value;
};

// 회비 금액 (app_config.dues_amount = 숫자). 캡처 인증이 이 금액을 찾는다. 없으면 null — 인증 버튼을 숨긴다.
export const fetchDuesAmount = async () => {
  const { data, error } = await supabase
    .from('app_config')
    .select('value')
    .eq('key', 'dues_amount')
    .maybeSingle();
  if (error) throw error;
  const n = Number(data?.value);
  return Number.isInteger(n) && n > 0 ? n : null;
};

// [Admin] 회비 금액 저장
export const saveDuesAmount = async (amount) => {
  const n = Number(amount);
  if (!Number.isInteger(n) || n <= 0) throw new Error('회비 금액은 0보다 큰 정수여야 합니다.');
  const { error } = await supabase
    .from('app_config')
    .upsert({ key: 'dues_amount', value: n }, { onConflict: 'key' });
  if (error) throw error;
  return n;
};

// 회비 캡처 인증 — 내 상태. { eligibility: 'ok'|'paid'|'exempt'|'need_form'|'no_profile', claimed, latest, ... }
// 가입 전에 입부 폼으로 낸 회비가 있으면 이 호출이 내 계정에 연결한다(claimed: true).
export const fetchDuesProofStatus = async () => {
  const { data, error } = await supabase.rpc('dues_my_proof_status');
  if (error) throw error;
  return data;
};

// 캡처를 긴 변 1600px JPEG 로 줄인다. 원본(수 MB·HEIC 등)을 그대로 보내지 않는다.
const shrinkImage = async (file, maxSide = 1600) => {
  const bitmap = await createImageBitmap(file);
  const scale = Math.min(1, maxSide / Math.max(bitmap.width, bitmap.height));
  const canvas = document.createElement('canvas');
  canvas.width = Math.round(bitmap.width * scale);
  canvas.height = Math.round(bitmap.height * scale);
  canvas.getContext('2d').drawImage(bitmap, 0, 0, canvas.width, canvas.height);
  bitmap.close?.();
  return canvas.toDataURL('image/jpeg', 0.85);
};

// 회비 캡처 올리기 → { ok, status: 'approved'|'pending_review'|'rejected'|'retry', reason } 또는 { ok: false, error }
// attempt: 「다시 찍어 주세요」 뒤의 두 번째 시도면 2 (또 안 읽히면 운영진 확인으로 넘어간다)
export const submitDuesProof = async (file, attempt = 1) => {
  let image;
  try {
    image = await shrinkImage(file);
  } catch {
    return { ok: false, error: 'bad_image' };
  }
  const { data: { session } } = await supabase.auth.getSession();
  if (!session?.access_token) return { ok: false, error: 'auth' };
  try {
    const response = await fetch('/.netlify/functions/dues-proof', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${session.access_token}` },
      body: JSON.stringify({ image, mime: 'image/jpeg', attempt }),
    });
    return await response.json();
  } catch {
    return { ok: false, error: 'network' };
  }
};

// [Admin] 회비 캡처 인증 목록·처리
export const fetchAdminDuesProofs = async (semester = null) => {
  const { data, error } = await supabase.rpc('admin_list_dues_proofs', { p_semester: semester });
  if (error) throw error;
  return data;
};

export const reviewDuesProof = async (id, action) => {
  const { data, error } = await supabase.rpc('admin_review_dues_proof', { p_id: id, p_action: action });
  if (error) throw error;
  if (!data?.success) throw new Error(data?.message || '처리하지 못했습니다.');
  return data;
};

// 캡처 보기 — 비공개 보관소라 1분짜리 주소를 받는다
export const getDuesProofImageUrl = async (path) => {
  const { data, error } = await supabase.storage.from('dues-proofs').createSignedUrl(path, 60);
  if (error) throw error;
  return data.signedUrl;
};

// 학기 캡처 지우기: DB 경로를 비우고 보관소 파일을 지운다. 파일 삭제가 실패하면 남은 개수를 돌려준다.
export const clearDuesProofImages = async (semester) => {
  const { data, error } = await supabase.rpc('admin_clear_dues_proof_images', { p_semester: semester });
  if (error) throw error;
  const paths = data?.paths || [];
  let failed = 0;
  for (let i = 0; i < paths.length; i += 100) {
    const { error: removeError } = await supabase.storage.from('dues-proofs').remove(paths.slice(i, i + 100));
    if (removeError) failed += Math.min(100, paths.length - i);
  }
  return { total: paths.length, failed };
};

// 홈 배너 설정 저장
export const saveOfficeHoursConfig = async (config) => {
  const { error } = await supabase
    .from('app_config')
    .upsert({ key: 'office_hours_config', value: config }, { onConflict: 'key' });
  if (error) throw error;
};

// 5. 아쉬워요 (수요조사)
export const sendMiss = async (gameId) => {
  // [FIX] details를 문자열이 아닌 JSON 구조로 변경하여 JSONB 호환성 확보
  await sendLog(gameId, 'MISS', { message: '입고 요청' });
  return { result: "success" };
};

// [Admin] Legacy placeholders
export const loginUser = async () => { throw new Error("useAuth().login을 사용하세요."); };
export const signupUser = async () => { throw new Error("useAuth().signup을 사용하세요."); };

// [Admin] 한국판 표지 검색용 NAVER API HUB 이미지 검색
export const searchKoreanImages = async (query) => {
  if (!query?.trim()) return [];

  try {
    const params = new URLSearchParams({
      query: query.trim(),
      display: '10',
      start: '1',
      sort: 'sim',
      filter: 'large',
      format: 'json',
    });
    const isDev = import.meta.env.DEV;
    const url = isDev
      ? `/naver-image-search?${params}`
      : `/.netlify/functions/naver-image-proxy?query=${encodeURIComponent(query.trim())}`;

    const headers = {};
    if (!isDev) {
      const { data: { session } } = await supabase.auth.getSession();
      if (!session?.access_token) throw new Error('관리자 로그인이 필요합니다.');
      headers.Authorization = `Bearer ${session.access_token}`;
    }

    const response = await fetch(url, { headers });
    const data = await response.json().catch(() => null);
    if (!response.ok) {
      console.error('[관리자 게임 추가][NAVER 이미지 검색 실패]', {
        query: query.trim(),
        status: response.status,
        statusText: response.statusText,
        response: data,
      });
      throw new Error(data?.errorMessage || data?.error?.message || data?.error || `이미지 검색 실패(${response.status})`);
    }

    const items = Array.isArray(data?.items) ? data.items : [];
    return items
      .filter(item => (item.image || item.link) && item.thumbnail)
      .map(item => ({
        title: item.title || '',
        image: item.image || item.link,
        thumbnail: item.thumbnail,
        width: Number(item.width || item.sizewidth) || null,
        height: Number(item.height || item.sizeheight) || null,
      }));
  } catch (e) {
    console.error('한국판 이미지 검색 중 오류:', e);
    throw e;
  }
};

// [관리자 게임 추가] Jev 장르 제안 — 실패해도 throw하지 않는다.
// 키 없음·잔액 0·장애·개발 서버(함수 없음)는 모두 { available: false }로 받아 제안 칩만 숨긴다.
export const suggestGenresAI = async (bggId, name) => {
  try {
    const { data: { session } } = await supabase.auth.getSession();
    if (!session?.access_token) return { available: false, reason: 'unauthenticated' };
    const params = new URLSearchParams({ bgg_id: String(bggId), name: name || '' });
    const response = await fetch(`/.netlify/functions/jev-genre-suggest?${params}`, {
      headers: { Authorization: `Bearer ${session.access_token}` },
    });
    const data = await response.json().catch(() => null);
    if (!response.ok || !data) return { available: false, reason: data?.error || `http_${response.status}` };
    return data;
  } catch (e) {
    console.error('[관리자 게임 추가][AI 장르 제안 실패]', e);
    return { available: false, reason: 'network' };
  }
};

// [BGG] XML 파싱 헬퍼 (검색 결과)
const parseBGGSearch = (xmlText) => {
  const items = [];
  const byId = new Map();
  const itemRegex = /<item[^>]*type="([a-z]+)"[^>]*id="(\d+)"[^>]*>([\s\S]*?)<\/item>/g;
  let match;
  while ((match = itemRegex.exec(xmlText)) !== null) {
    const type = match[1];
    const id = match[2];
    const inner = match[3];
    if (type !== 'boardgame' && type !== 'boardgameexpansion') continue;
    // BGG는 확장판을 boardgame 타입으로도 이중 등록한다 → id 기준으로 합치고 확장 여부만 표시
    if (byId.has(id)) {
      if (type === 'boardgameexpansion') byId.get(id).isExpansion = true;
      continue;
    }
    // 영어(primary) 또는 한국어(alternate) 이름 모두 지원
    const primaryNameMatch = inner.match(/<name[^>]*type="primary"[^>]*value="([^"]+)"/);
    const alternateNameMatch = inner.match(/<name[^>]*type="alternate"[^>]*value="([^"]+)"/);
    const nameMatch = primaryNameMatch || alternateNameMatch;
    const yearMatch = inner.match(/<yearpublished[^>]*value="([^"]+)"/);
    if (nameMatch) {
      const item = {
        id,
        name: nameMatch[1],
        year: yearMatch ? yearMatch[1] : '',
        isExpansion: type === 'boardgameexpansion'
      };
      byId.set(id, item);
      items.push(item);
    }
  }
  return items;
};

// [BGG] XML 파싱 헬퍼 (상세 정보)
const parseBGGDetail = (xmlText) => {
  const idMatch = xmlText.match(/<item[^>]*id="(\d+)"/);
  const typeMatch = xmlText.match(/<item[^>]*type="([a-z]+)"/);
  const numWeightsMatch = xmlText.match(/<numweights[^>]*value="(\d+)"/);
  // primary 이름을 먼저 찾고, 없으면 alternate 이름 사용 (다국어 지원)
  const primaryNameMatch = xmlText.match(/<name[^>]*type="primary"[^>]*value="([^"]+)"/);
  const alternateNameMatch = xmlText.match(/<name[^>]*type="alternate"[^>]*value="([^"]+)"/);
  const nameMatch = primaryNameMatch || alternateNameMatch;
  const thumbMatch = xmlText.match(/<thumbnail>(.*?)<\/thumbnail>/);
  const minPMatch = xmlText.match(/<minplayers[^>]*value="(\d+)"/);
  const maxPMatch = xmlText.match(/<maxplayers[^>]*value="(\d+)"/);
  const weightMatch = xmlText.match(/<averageweight[^>]*value="([^"]+)"/);
  const minPTimeMatch = xmlText.match(/<minplaytime[^>]*value="(\d+)"/);
  const maxPTimeMatch = xmlText.match(/<maxplaytime[^>]*value="(\d+)"/);

  let thumbnail = thumbMatch ? thumbMatch[1].trim() : '';
  // thumbnail URL이 protocol 없이 //로 시작하면 https: 붙이기
  if (thumbnail && thumbnail.startsWith('//')) {
    thumbnail = 'https:' + thumbnail;
  }

  // 카테고리/장르 파싱
  const genres = [];
  const categoryRegex = /<link[^>]*type="boardgamecategory"[^>]*value="([^"]+)"/g;
  let categoryMatch;
  while ((categoryMatch = categoryRegex.exec(xmlText)) !== null) {
    genres.push(categoryMatch[1]);
  }

  // 메커니즘 파싱
  const mechanics = [];
  const mechanicRegex = /<link[^>]*type="boardgamemechanic"[^>]*value="([^"]+)"/g;
  let mechanicMatch;
  while ((mechanicMatch = mechanicRegex.exec(xmlText)) !== null) {
    mechanics.push(mechanicMatch[1]);
  }

  return {
    id: idMatch ? idMatch[1] : '',
    type: typeMatch ? typeMatch[1] : '',
    numWeights: numWeightsMatch ? parseInt(numWeightsMatch[1], 10) : 0,
    name: nameMatch ? nameMatch[1] : '',
    thumbnail: thumbnail,
    minPlayers: minPMatch ? minPMatch[1] : '',
    maxPlayers: maxPMatch ? maxPMatch[1] : '',
    weight: weightMatch ? parseFloat(weightMatch[1]).toFixed(2) : '',
    minPlaytime: minPTimeMatch ? minPTimeMatch[1] : '',
    maxPlaytime: maxPTimeMatch ? maxPTimeMatch[1] : '',
    genres: genres,
    mechanics: mechanics
  };
};

// [BGG] 게임 검색 (이름으로)
export const searchBGG = async (query) => {
  if (!query) return [];

  try {
    let url;
    let response;

    if (import.meta.env.DEV) {
      // DEV: Vite 프록시 사용
      url = `/bgg-search?query=${encodeURIComponent(query)}&type=boardgame,boardgameexpansion`;
      response = await fetch(url);

      if (!response.ok) {
        const responseBody = await response.text().catch(() => '');
        console.error('[관리자 게임 추가][BGG 이름 검색 실패]', {
          query,
          status: response.status,
          statusText: response.statusText,
          response: responseBody.slice(0, 500),
        });
        throw new Error(`BGG 요청 실패: ${response.status}`);
      }

      const xmlText = await response.text();
      return parseBGGSearch(xmlText);
    } else {
      // PROD: Netlify 함수 사용
      url = `/.netlify/functions/bgg-proxy?action=search&query=${encodeURIComponent(query)}`;
      response = await fetch(url);

      if (response.status === 202) {
        throw new Error('BGG 서버가 준비중입니다. 잠시 후 다시 시도해주세요.');
      }

      if (!response.ok) {
        const responseBody = await response.text().catch(() => '');
        console.error('[관리자 게임 추가][BGG 이름 검색 실패]', {
          query,
          status: response.status,
          statusText: response.statusText,
          response: responseBody.slice(0, 500),
        });
        throw new Error(`BGG 요청 실패: ${response.status}`);
      }

      const data = await response.json();
      return data.items || [];
    }
  } catch (e) {
    console.error('searchBGG 실패:', e);
    throw e;
  }
};

// [BGG] 게임 상세 조회 (BGG ID로)
export const fetchBGGGame = async (bggId) => {
  if (!bggId) return null;

  try {
    let url;
    let response;

    if (import.meta.env.DEV) {
      // DEV: Vite 프록시 사용
      url = `/bgg-thing?id=${bggId}&stats=1`;
      console.log('📥 DEV fetchBGGGame 요청:', url);
      response = await fetch(url);

      if (!response.ok) {
        const responseBody = await response.text().catch(() => '');
        console.error('[관리자 게임 추가][BGG 상세 조회 실패]', {
          bggId,
          status: response.status,
          statusText: response.statusText,
          response: responseBody.slice(0, 500),
        });
        throw new Error(`BGG 요청 실패: ${response.status}`);
      }

      const xmlText = await response.text();
      console.log('📄 XML 응답 첫 500자:', xmlText.substring(0, 500));
      const detail = parseBGGDetail(xmlText);
      console.log('✅ 파싱된 상세정보:', detail);
      return detail;
    } else {
      // PROD: Netlify 함수 사용
      url = `/.netlify/functions/bgg-proxy?action=detail&id=${bggId}`;

      // 202 Retry 로직 (클라이언트 측 안전성)
      let attempts = 0;
      while (attempts < 3) {
        response = await fetch(url);
        if (response.status !== 202) break;
        await new Promise(r => setTimeout(r, 1500));
        attempts++;
      }

      if (response.status === 202) {
        throw new Error('BGG 서버가 준비중입니다. 잠시 후 다시 시도해주세요.');
      }

      if (!response.ok) {
        const responseBody = await response.text().catch(() => '');
        console.error('[관리자 게임 추가][BGG 상세 조회 실패]', {
          bggId,
          status: response.status,
          statusText: response.statusText,
          response: responseBody.slice(0, 500),
        });
        throw new Error(`BGG 요청 실패: ${response.status}`);
      }

      const data = await response.json();
      if (data.error) throw new Error(data.error);
      return data;
    }
  } catch (e) {
    console.error('fetchBGGGame 실패:', e);
    throw e;
  }
};

// [Admin] 게임 추가 (개선됨)
export const addGame = async (gameData) => {
  // 1. Games 테이블 추가
  const { data: newGame, error } = await supabase
    .from('games')
    .insert([{
      name: gameData.name,
      category: gameData.category || '보드게임',
      min_players: gameData.min_players || null,
      max_players: gameData.max_players || null,
      min_playtime: gameData.min_playtime || null,
      max_playtime: gameData.max_playtime || null,
      playingtime: gameData.playingtime,
      difficulty: gameData.difficulty === "" ? null : gameData.difficulty,
      image: gameData.image,
      video_url: gameData.video_url,
      recommendation_text: gameData.recommendation_text,
      manual_url: gameData.manual_url,
      tags: gameData.tags,
      owner: gameData.owner,
      is_rentable: gameData.is_rentable !== false,
      bgg_id: gameData.bgg_id || null,
      ...(gameData.base_game_id !== undefined ? { base_game_id: gameData.base_game_id || null } : {}),
      genres: gameData.genres || null,
      total_views: 0,
      quantity: 1,
      available_count: 1
    }])
    .select()
    .single();

  if (error) {
    console.error('[addGame] Error inserting game:', error);
    throw error;
  }

  return newGame;
};

// [Admin] BGG ID가 같은 게임만 기존 재고로 취급한다.
export const checkGameExists = async (bggId) => {
  const normalizedId = String(bggId ?? '').trim();
  if (!normalizedId) return [];

  const { data, error } = await supabase
    .from('games')
    .select('id, name, quantity, bgg_id, owner, retired_at')
    .eq('bgg_id', normalizedId);

  if (error) throw error;
  return data || [];
};

// [Admin] 기존 게임에 재고(Copy) 추가 — 원자적 증가 RPC (동시 클릭 시 증가분 유실 방지)
export const addGameCopy = async (gameId) => {
  const { data, error } = await supabase.rpc('add_game_copy', { p_game_id: gameId });
  if (error) {
    console.error('[addGameCopy] RPC error:', error);
    throw error;
  }
  if (!data.success) throw new Error(data.message);
  return data;
};

// [Admin] 설정 저장 (DB: app_config)
export const saveConfig = async (newConfig) => {
  const DEFAULT_KEY = 'recommendations';

  // Supabase에 Upsert (Insert or Update)
  const { error } = await supabase
    .from('app_config')
    .upsert({
      key: DEFAULT_KEY,
      value: newConfig,
      updated_at: new Date()
    }, { onConflict: 'key' });

  if (error) {
    console.error("설정 저장 실패:", error);
    throw error;
  }

  // [SWR] 관리자가 설정 변경 후 다음 홈 진입 시 즉시 반영되도록 캐시 무효화
  try { localStorage.removeItem('config_cache'); } catch (e) { /* ignore */ }
};

/**
 * 전체 사용자 목록을 가져오며, 각 사용자의 역할(관리자, 집행부 등) 정보를 병합합니다.
 * 
 * @returns {Promise<Array>} 역할 정보가 포함된 프로필 배열
 */
export const fetchUsers = async () => {
  // 1. 프로필 조회
  const { data: profiles, error: profileError } = await supabase
    .from('profiles')
    .select('id, name, student_id, phone, is_paid, joined_semester, status, last_paid_semester')
    .order('name');

  if (profileError) {
    console.error('Error fetching profiles:', profileError);
    return [];
  }

  // 2. 역할 조회 (전체 가져오기) - 실패해도 프로필은 반환
  let roles = [];
  try {
    const { data, error } = await supabase
      .from('user_roles')
      .select('user_id, role_key');
    if (error) throw error;
    roles = data;
  } catch (e) {
    console.warn('Error fetching roles (might be RLS):', e);
    // 역할 조회 실패 시 빈 배열로 진행
  }

  // 3. 데이터 병합
  const roleMap = {};
  if (roles) {
    roles.forEach(r => {
      if (!roleMap[r.user_id]) roleMap[r.user_id] = [];
      roleMap[r.user_id].push(r.role_key);
    });
  }

  return profiles.map(profile => ({
    ...profile,
    roles: roleMap[profile.id] || []
  }));
};

/**
 * 특정 사용자의 상세 프로필(전화번호 포함)을 가져옵니다.
 *
 * @param {string} userId - 사용자 UUID
 * @returns {Promise<Object|null>} 프로필 객체
 */
export const fetchUserProfile = async (userId) => {
  // [SECURITY] 상세 조회 시에만 phone 포함 (API_FIELDS에서 관리)
  const { data, error } = await supabase
    .from('profiles')
    .select(API_FIELDS.USER_PROFILE_DETAIL.fields.join(', '))
    .eq('id', userId)
    .single();

  if (error) {
    console.error('Error fetching profile:', error);
    return null;
  }
  return data;
};

/**
 * 게임의 기본 정보(이름, 카테고리, 태그 등)를 수정합니다.
 * 
 * @param {Object} gameData - 수정할 게임 데이터 (game_id 필수)
 * @throws {Error} DB 업데이트 실패 시
 */
export const editGame = async (gameData) => {
  const { error } = await supabase
    .from('games')
    .update({
      ...(gameData.bgg_id !== undefined ? { bgg_id: gameData.bgg_id || null } : {}),
      ...(gameData.base_game_id !== undefined ? { base_game_id: gameData.base_game_id || null } : {}),
      name: gameData.name,
      category: gameData.category,
      min_players: gameData.min_players,
      max_players: gameData.max_players,
      min_playtime: gameData.min_playtime,
      max_playtime: gameData.max_playtime,
      playingtime: gameData.playingtime,
      genres: gameData.genres,
      difficulty: gameData.difficulty === "" ? null : gameData.difficulty, // [FIX] 빈 문자열은 numeric 타입 에러 방지
      tags: gameData.tags,
      image: gameData.image,
      video_url: gameData.video_url,
      recommendation_text: gameData.recommendation_text,
      manual_url: gameData.manual_url,
      owner: gameData.owner,
      is_rentable: gameData.is_rentable !== false // [NEW] 대여 가능 여부
    })
    .eq('id', gameData.game_id);
  if (error) {
    console.error('[editGame] Error updating game:', error);
    throw error;
  }
};

/**
 * 관리자용 게임 상태 변경 함수입니다. (RPC 연동)
 * '대여중'(RENTED) 또는 '대여가능'(AVAILABLE) 상태로 강제 전환합니다.
 * 
 * @param {number} gameId - 게임 ID
 * @param {string} newStatus - 변경할 한국어 상태명
 * @param {string} [renterName] - 대여자 이름 (수기 입력/비회원용)
 * @param {string} [userId] - 대여자 UUID (회원용)
 * @param {string} [rentalId] - 특정 대여 기록 UUID (정밀 타겟팅용)
 * @returns {Promise<Object>} 성공 여부 객체
 * @throws {Error} RPC 오류 또는 처리 실패 시
 */
export const adminUpdateGame = async (gameId, newStatus, renterName, userId, rentalId) => {
  const statusKey = koreanToStatus(newStatus) || 'AVAILABLE';

  if (statusKey === 'RENTED') {
    const { data, error } = await supabase.rpc('admin_rent_game', {
      p_game_id: gameId,
      p_renter_name: renterName || (userId ? "회원" : "관리자"),
      p_user_id: userId || null,
      p_rental_id: rentalId
    });
    if (error) throw error;
    if (!data.success) throw new Error(data.message);

  } else if (statusKey === 'AVAILABLE') {
    const { data, error } = await supabase.rpc('admin_return_game', {
      p_game_id: gameId,
      p_renter_name: renterName,
      p_user_id: userId,
      p_rental_id: rentalId
    });
    if (error) throw error;
    if (!data.success) throw new Error(data.message);

  } else {
    // 그 외 상태 — 로그만 남김 (분실은 markGameLost 사용)
    await sendLog(gameId, 'STATUS_CHANGE', { status: newStatus });
  }
};

/**
 * 게임 분실 처리 (RPC 연동, 트랜잭션)
 * 활성 대여 건을 종료하고 총 재고(quantity)를 1개 차감합니다.
 * 남은 재고가 0이 되면 자동으로 '대여 불가'(is_rentable=false)로 전환됩니다.
 *
 * @param {number} gameId - 게임 ID
 * @param {string} [rentalId] - 분실 대상 대여 기록 UUID (여러 건 대여 중이면 필수)
 * @returns {Promise<Object>} { success, remaining_quantity, message }
 * @throws {Error} RPC 오류 또는 처리 실패 시
 */
export const markGameLost = async (gameId, rentalId) => {
  const { data, error } = await supabase.rpc('admin_mark_lost', {
    p_game_id: gameId,
    p_rental_id: rentalId || null
  });
  if (error) throw error;
  if (!data.success) throw new Error(data.message);
  return data;
};

// ===== 소유자 보관(OWNER)·떠난 게임(retired_at) — 2026-11-29, 관리자 전용 =====
const callAdminRpc = async (fn, params) => {
  const { data, error } = await supabase.rpc(fn, params);
  if (error) throw error;
  if (!data?.success) throw new Error(data?.message || '처리하지 못했습니다.');
  return data;
};

/** 소유자 회수: rentalId(열린 대여)를 소유자 보관으로 바꾸거나, 없으면 남은 재고 1개를 소유자 보관으로 잡는다 */
export const adminOwnerReclaim = (gameId, rentalId) =>
  callAdminRpc('admin_owner_reclaim', { p_game_id: gameId, p_rental_id: rentalId || null });

/** 소유자 보관 → 돌아옴 */
export const adminOwnerReturn = (gameId, rentalId) =>
  callAdminRpc('admin_owner_return', { p_game_id: gameId, p_rental_id: rentalId || null });

/** 떠난 게임: 재고 1개를 영영 뺀다 (소유자 보관 건을 닫으며, 또는 남은 재고에서). 마지막 1개면 목록에서 빠진다 */
export const adminRetireGame = (gameId, rentalId, note) =>
  callAdminRpc('admin_retire_game', { p_game_id: gameId, p_rental_id: rentalId || null, p_note: note || null });

/** 떠난 게임 되살리기 — 옛 행을 다시 연다. owner 가 비면 동아리 소유 */
export const adminRestoreGame = (gameId, owner, quantity = 1) =>
  callAdminRpc('admin_restore_game', { p_game_id: gameId, p_owner: owner || null, p_quantity: quantity });

/**
 * 관리자 찜 취소 (RPC 연동)
 * rental_id 단위로 정확히 한 건만 취소합니다. 수기 찜(user_id 없음)도 처리 가능.
 *
 * @param {number} gameId - 게임 ID
 * @param {string} [rentalId] - 취소할 찜 기록 UUID (미지정 시 활성 찜 1건일 때만 자동 지정)
 * @returns {Promise<Object>} { success, message }
 * @throws {Error} RPC 오류 또는 처리 실패 시
 */
export const adminCancelDibs = async (gameId, rentalId) => {
  const { data, error } = await supabase.rpc('admin_cancel_dibs', {
    p_game_id: gameId,
    p_rental_id: rentalId || null
  });
  if (error) throw error;
  if (!data.success) throw new Error(data.message);
  return data;
};

// [Deleted] adminRentSpecificCopy (Legacy)
// [Deleted] adminReturnSpecificCopy (Legacy)

/**
 * 특정 대여자의 대여 건들을 일괄 반납 처리합니다.
 * targetRentalId가 제공되면 해당 건만 처리합니다.
 * 
 * @param {string} [renterName] - 대여자 이름
 * @param {string} [targetUserId] - 대상 사용자 UUID
 * @param {number} [targetGameId] - 대상 게임 ID
 * @param {string} [targetRentalId] - 특정 대여 기록 UUID
 * @returns {Promise<Object>} 처리 결과 { status, count }
 */
export const returnGamesByRenter = async (renterName, targetUserId, targetGameId, targetRentalId) => {
  // 1. 활성 RENT 목록 조회 (서버 사이드 필터 — 전체 테이블 다운로드 방지)
  let query = supabase
    .from('rentals')
    .select('rental_id, game_id, user_id, renter_name')
    .is('returned_at', null)
    .eq('type', 'RENT');

  if (targetRentalId) query = query.eq('rental_id', targetRentalId);
  if (targetGameId) query = query.eq('game_id', targetGameId);
  if (targetUserId) query = query.eq('user_id', targetUserId);
  else if (renterName) query = query.eq('renter_name', renterName);

  const { data, error } = await query;
  if (error) throw error;

  const activeRentals = data || [];

  // 3. 반납 처리 (개별 실패는 swallow하고 count로 반영)
  let successCount = 0;
  for (const rental of activeRentals) {
    try {
      const { data: rpcData, error: rpcError } = await supabase.rpc('admin_return_game', {
        p_game_id: rental.game_id,
        p_renter_name: rental.renter_name,
        p_user_id: rental.user_id,
        p_rental_id: rental.rental_id
      });

      if (rpcError) {
        console.error(`[Error] Return RPC Failed(GameID: ${rental.game_id})`, rpcError);
      } else if (!rpcData.success) {
        console.error(`[Fail] Return result false: ${rpcData.message}`);
      } else {
        successCount++;
      }
    } catch (e) {
      console.error("반납 중 에러:", e);
    }
  }
  return { count: successCount };
};

/**
 * 특정 대여자의 대여 건 만료일(due_date)을 24시 자정 기준으로 연장합니다.
 * targetRentalId가 제공되면 해당 건만 처리합니다.
 * 
 * @param {string} [renterName]
 * @param {string} [targetUserId]
 * @param {number} [targetGameId]
 * @param {string} [targetRentalId]
 * @param {number} [days=7]
 * @returns {Promise<Object>}
 */
export const extendRentalsByRenter = async (renterName, targetUserId, targetGameId, targetRentalId, days = 7) => {
  const { data, error } = await supabase.rpc('admin_extend_rentals', {
    p_user_id: targetUserId || null,
    p_renter_name: renterName || null,
    p_game_id: targetGameId || null,
    p_rental_id: targetRentalId || null,
    p_days: parseInt(days) || 7
  });
  if (error) throw error;
  return {
    count: data.success ? (data.count ?? 1) : 0,
    message: data.message
  };
};

/**
 * 특정 대여자의 찜(예약) 기록을 일괄적으로 대여 상태로 승인(수령) 처리합니다.
 * 
 * @param {string} [renterName] - 대여자 이름
 * @param {string} [userId] - 사용자 UUID
 * @returns {Promise<Object>} 처리 결과 리포트
 */
export const approveDibsByRenter = async (renterName, userId) => {
  let reservedList = [];

  // 1. 회원 ID로 조회
  if (userId) {
    const { data, error } = await supabase
      .from('rentals')
      .select('rental_id, game_id, games(name)') // [FIX] game_copies 제거
      .eq('user_id', userId)
      .eq('type', 'DIBS')
      .is('returned_at', null);

    if (error) console.error("회원 찜 조회 실패:", error);
    if (data) reservedList = [...data];
  }

  // 2. 이름으로 조회 (수기 예약 포함)
  if (renterName) {
    const { data: manualReserved, error } = await supabase
      .from('rentals')
      .select('rental_id, game_id, games(name)') // [FIX]
      .eq('renter_name', renterName)
      .eq('type', 'DIBS')
      .is('returned_at', null);

    if (error) console.error("이름 찜 조회 실패:", error);
    if (manualReserved && manualReserved.length > 0) {
      reservedList = [...reservedList, ...manualReserved];
    }
  }

  // 3. 중복 제거 (rental_id 기준)
  const uniqueRentals = [];
  const seenIds = new Set();
  const alreadyAddedGameIds = new Set(); // 같은 게임 중복 방지 (다중 찜 방지)

  for (const r of reservedList) {
    if (!seenIds.has(r.rental_id)) {
      // (선택) 같은 게임을 여러 번 찜했을 경우 하나만 승인? -> 일단 정책상 중복 찜 불가하므로 그대로 진행
      seenIds.add(r.rental_id);
      uniqueRentals.push(r);
    }
  }

  // 조기 반환: 처리할 찜이 없음
  if (uniqueRentals.length === 0) {
    return {
      count: 0,
      total: 0,
      failed: 0,
      message: "처리할 찜이 없습니다."
    };
  }

  // 4. [개선] 병렬 처리 + game_id 직접 전달
  const processingPromises = uniqueRentals.map(async (reserved) => {
    // [FIX] game_id 사용
    const gameId = reserved.game_id;
    const gameName = reserved.games?.name || "알 수 없음";

    if (!gameId) {
      return {
        success: false,
        gameName: gameName,
        error: "Game ID 누락"
      };
    }

    try {
      // [FIX] admin_rent_game RPC 사용 (트랜잭션)
      // renterName과 userId를 명확히 전달
      const { data, error } = await supabase.rpc('admin_rent_game', {
        p_game_id: gameId,
        p_renter_name: renterName || "관리자",
        p_user_id: userId || null,
        p_rental_id: reserved.rental_id // [FIX] 특정 찜 기록을 대여로 전환
      });

      if (error) throw error;
      if (!data.success) throw new Error(data.message);

      return { success: true, gameName: gameName };

    } catch (e) {
      return {
        success: false,
        gameName: gameName,
        error: e.message || "예외 발생"
      };
    }
  });

  const results = await Promise.allSettled(processingPromises);

  // 결과 집계
  let successCount = 0;
  let failCount = 0;
  const failedGames = [];

  results.forEach((result, idx) => {
    if (result.status === 'fulfilled' && result.value.success) {
      successCount++;
    } else {
      failCount++;
      const errorInfo = result.status === 'fulfilled'
        ? result.value
        : { gameName: uniqueRentals[idx]?.games?.name || '알 수 없음', error: '처리 실패' };
      failedGames.push(errorInfo);
    }
  });

  return {
    count: successCount,
    total: uniqueRentals.length,
    failed: failCount,
    failedGames: failedGames,
    message: successCount > 0
      ? `${successCount}건 수령 완료${failCount > 0 ? ` (${failCount}건 실패)` : ''} `
      : "모든 처리가 실패했습니다."
  };
};

export const deleteGame = async (gameId) => {
  // 1. 삭제할 게임의 이미지 URL 미리 가져오기
  const { data: gameInfo, error: fetchError } = await supabase
    .from('games')
    .select('image')
    .eq('id', gameId)
    .single();

  if (fetchError) throw fetchError;
  const targetImageUrl = gameInfo?.image;

  // 2. [Updated] 안전 삭제 RPC 사용
  const { data, error } = await supabase.rpc('safe_delete_game', { p_game_id: gameId });

  if (error) throw error;
  if (!data.success) throw new Error(data.message);

  // 3. 이미지 보존 검사 및 스토리지 삭제 진행
  // 삭제 대상 파일이고 실제로 삭제까지 완료(?)된 상황에서만 작동
  if (targetImageUrl && targetImageUrl.includes('supabase.co') && targetImageUrl.includes('/storage/v1/object/public/game-images/')) {
    try {
      // 3-1. 동일한 이미지 URL을 사용하는 다른 게임이 있는지 확인 (해당 게임은 이미 삭제되었으므로 0이어야 안 씀)
      const { count, error: countError } = await supabase
        .from('games')
        .select('id', { count: 'exact', head: true })
        .eq('image', targetImageUrl);

      if (!countError && count === 0) {
        // 3-2. 스토리지 파일명 추출
        const urlParts = targetImageUrl.split('/game-images/');
        if (urlParts.length === 2) {
          const fileName = urlParts[1];
          // 3-3. 스토리지 물리파일 삭제 호출
          const { error: storageError } = await supabase.storage
            .from('game-images')
            .remove([fileName]);

          if (storageError) {
            console.error("Storage image delete failed:", storageError);
          }
        }
      }
    } catch (e) {
      console.error("Error checking/deleting associated image:", e);
    }
  }

  return data;
};

export const fetchGameLogs = async (gameId) => {
  const { data, error } = await supabase
    .from('logs')
    .select('*, profiles(name, phone)')
    .eq('game_id', gameId)
    .order('created_at', { ascending: false });
  if (error) throw error;

  return data.map(log => ({
    ...log,
    date: log.created_at,
    type: log.action_type,
    value: log.details,
    userName: log.profiles?.name || null,
    userPhone: log.profiles?.phone || null
  }));
};

export const fetchAllLogs = async () => {
  const { data, error } = await supabase
    .from('logs')
    .select('*, games(name), profiles(name, phone)')
    .order('created_at', { ascending: false });
  if (error) throw error;

  return data.map(log => ({
    ...log,
    date: log.created_at,
    type: log.action_type,
    value: log.details,
    gameName: log.games?.name || "알 수 없음",
    userName: log.profiles?.name || null,
    userPhone: log.profiles?.phone || null
  }));
};

// [MyPage]
// 현재 로그인 사용자의 활성 대여(찜·대여 중) 목록 반환. 에러 시 throw.
export const fetchMyRentals = async () => {
  // [SECURITY] 클라이언트가 임의의 userId를 넘기지 못하도록 auth.uid() 사용
  const { data: { user }, error: authError } = await supabase.auth.getUser();
  if (authError || !user) throw authError || new Error("인증 오류");

  const { data, error } = await supabase
    .from('rentals')
    .select(`
      rental_id,
      borrowed_at,
      due_date,
      returned_at,
      type,
      game_id,
      games (id, name, image, video_url, manual_url)
    `)
    .eq('user_id', user.id)
    .order('borrowed_at', { ascending: false });

  if (error) throw error;

  // 데이터 가공 (Flatten)
  return data.map(r => ({
    rentalId: r.rental_id,
    borrowedAt: r.borrowed_at,
    dueDate: r.due_date,
    returnedAt: r.returned_at,
    type: r.type || 'RENT',
    gameId: r.game_id,
    gameName: r.games?.name || "알 수 없는 게임",
    gameImage: r.games?.image,
    videoUrl: r.games?.video_url,
    manualUrl: r.games?.manual_url,
    status: r.returned_at ? "반납완료" : (r.type === "DIBS" ? "찜(예약)" : "대여중")
  })).filter(r => {
    if (r.returnedAt) return false;
    // 소유자 보관(OWNER)은 회원 대여가 아니다 (user_id 를 비워 두지만 혹시 남아도 숨김)
    if (r.type === 'OWNER') return false;
    // 찜(DIBS) 만료분은 숨김
    if (r.type === 'DIBS' && r.dueDate && new Date() > new Date(r.dueDate)) return false;
    return true;
  });
};

const MY_RENTAL_HISTORY_CLOSURE_STATUSES = new Set(['RETURNED', 'LOST']);
const MY_RENTAL_HISTORY_TYPES = new Set(['RENT']);

const getRentalDateAnomalyReason = (borrowedAt, returnedAt) => {
  if (!borrowedAt) return 'MISSING_BORROWED_AT';
  if (!returnedAt) return 'MISSING_RETURNED_AT';

  const borrowedTime = Date.parse(borrowedAt);
  const returnedTime = Date.parse(returnedAt);

  if (!Number.isFinite(borrowedTime)) return 'INVALID_BORROWED_AT';
  if (!Number.isFinite(returnedTime)) return 'INVALID_RETURNED_AT';
  if (returnedTime < borrowedTime) return 'RETURNED_BEFORE_BORROWED';

  return null;
};

// 현재 로그인 사용자의 대여 이력 반환. 에러 시 throw.
export const fetchMyRentalHistory = async () => {
  const { data: { user }, error: authError } = await supabase.auth.getUser();
  if (authError || !user) throw authError || new Error("인증 오류");

  const { data, error } = await supabase.rpc('get_my_rental_history');

  if (error) throw error;
  if (!Array.isArray(data)) throw new Error("대여 이력 응답 형식이 올바르지 않습니다.");

  return data.map(r => {
    if (!r || typeof r !== 'object' || !r.rental_id) {
      throw new Error("대여 이력 행 형식이 올바르지 않습니다.");
    }

    const closureStatus = MY_RENTAL_HISTORY_CLOSURE_STATUSES.has(r.closure_status)
      ? r.closure_status
      : 'UNKNOWN';
    const rentalType = MY_RENTAL_HISTORY_TYPES.has(r.type) ? r.type : 'UNKNOWN';
    const dateAnomalyReason = getRentalDateAnomalyReason(r.borrowed_at, r.returned_at);

    return {
      rentalId: r.rental_id,
      gameId: r.game_id,
      gameName: r.game_name || "알 수 없는 게임",
      gameImage: r.game_image,
      borrowedAt: r.borrowed_at,
      returnedAt: r.returned_at,
      type: rentalType,
      closureStatus,
      dateAnomaly: dateAnomalyReason !== null,
      dateAnomalyReason,
    };
  });
};


// ==========================================
// [Kiosk & Points System APIs]
// ==========================================

/**
 * 현재 로그인 사용자의 포인트 거래 내역을 가져옵니다.
 * 클라이언트가 userId를 위조하지 못하도록 auth.uid() 사용.
 *
 * @returns {Promise<Array>} 포인트 거래 내역 배열
 */
export const fetchPointHistory = async () => {
  const { data: { user }, error: authError } = await supabase.auth.getUser();
  if (authError || !user) {
    console.error("사용자 인증 실패:", authError);
    return [];
  }

  const { data, error } = await supabase
    .from('point_transactions')
    .select('*')
    .eq('user_id', user.id)
    .order('created_at', { ascending: false });

  if (error) {
    console.error("포인트 내역 로딩 실패:", error);
    return [];
  }
  return data;
};

/**
 * 보드게임 매치 결과를 등록하고 포인트(MVP 등)를 지급합니다.
 * 
 * @param {number} gameId - 게임 ID
 * @param {Array<string>} playerIds - 참가자 UUID 배열
 * @param {Array<string>} winnerIds - 승리자 UUID 배열
 * @returns {Promise<Object>} 성공 여부 객체
 */
export const registerMatch = async (gameId, playerIds, winnerIds) => {
  // playerIds, winnerIds: array of UUIDs
  const { data, error } = await supabase.rpc('register_match_result', {
    p_game_id: gameId,
    p_player_ids: playerIds,
    p_winner_ids: winnerIds
  });

  if (error) {
    console.error("Match Register Error:", error);
    return { success: false, message: error.message };
  }
  return { success: true };
};

/**
 * 현재 로그인 사용자의 가용 포인트를 조회합니다.
 * 클라이언트가 userId를 위조하지 못하도록 auth.uid() 사용.
 *
 * @returns {Promise<number>} 현재 포인트
 */
export const fetchUserPoints = async () => {
  const { data: { user }, error: authError } = await supabase.auth.getUser();
  if (authError || !user) return 0;

  const { data, error } = await supabase
    .from('profiles')
    .select('current_points')
    .eq('id', user.id)
    .single();

  if (error) return 0;
  return data?.current_points || 0;
};

// [NEW] 가입 학기 본인 수정 (1회용)
export const updateMySemester = async (newSemester) => {
  const { data, error } = await supabase.rpc('update_my_semester', { new_semester: newSemester });
  if (error) throw error;
  if (!data?.success) throw new Error(data?.message || '업데이트 실패');
  return data;
};

/**
 * 키오스크 대여자 선택 목록을 가져옵니다.
 *
 * fetchUsers() 를 쓰지 않는 이유:
 *   fetchUsers 는 phone·is_paid·joined_semester·status·last_paid_semester·역할까지
 *   전부 내려주는데, 키오스크가 실제로 쓰는 건 id / name / student_id 뿐이다.
 *   그 데이터는 localStorage('kiosk_users')에 평문 JSON 으로 저장되므로,
 *   필요 없는 개인정보(특히 전화번호)를 태블릿에 쌓아둘 이유가 없다.
 *
 * @returns {Promise<Array<{id: string, name: string, student_id: string}>>}
 */
export const kioskListUsers = async () => {
  const { data, error } = await supabase.rpc('kiosk_list_users');

  if (error) {
    console.error("Kiosk List Users Error:", error);
    throw error;
  }

  return data || [];
};

const normalizeKioskRentalRows = (rows) => (rows || []).map((row) => ({
  rental_id: row.rental_id,
  user_id: row.user_id,
  game_id: row.game_id,
  borrowed_at: row.borrowed_at,
  due_date: row.due_date,
  returned_at: row.returned_at,
  type: row.type,
  renter_name: row.renter_name,
  profiles: row.profile_id ? {
    id: row.profile_id,
    name: row.profile_name,
    student_id: row.profile_student_id
  } : null,
  game: {
    id: row.game_id,
    name: row.game_name,
    image: row.game_image
  }
}));

/** 키오스크 예약 수령 목록을 권한 제한 RPC로 가져옵니다. */
export const kioskListActiveReservations = async () => {
  const { data, error } = await supabase.rpc('kiosk_list_active_reservations');

  if (error) {
    console.error("Kiosk Active Reservations Error:", error);
    throw error;
  }

  return normalizeKioskRentalRows(data);
};

/** 키오스크 반납 목록을 권한 제한 RPC로 가져옵니다. */
export const kioskListActiveRentals = async () => {
  const { data, error } = await supabase.rpc('kiosk_list_active_rentals');

  if (error) {
    console.error("Kiosk Active Rentals Error:", error);
    throw error;
  }

  return normalizeKioskRentalRows(data);
};

/**
 * 키오스크용 간편 반납 처리 함수입니다.
 *
 * @param {number} gameId - 게임 ID
 * @param {string} userId - 사용자 UUID
 * @param {string} rentalId - 반납할 정확한 대여 기록 UUID (필수)
 * @returns {Promise<Object>} 처리 결과 객체
 */
export const kioskReturn = async (gameId, userId, rentalId) => {
  if (!rentalId) throw new Error('반납할 대여 건을 선택해주세요.');
  const { data, error } = await supabase.rpc('kiosk_return', {
    p_game_id: gameId,
    p_user_id: userId,
    p_rental_id: rentalId
  });

  if (error) {
    console.error("Kiosk Return Error:", error);
    return { success: false, message: error.message };
  }

  return data;
};

// [Kiosk] 16. 키오스크 간편 대여 (RPC) [NEW]
/**
 * 키오스크용 간편 대여 처리 함수입니다.
 * 
 * @param {number} gameId - 게임 ID
 * @param {string} userId - 사용자 UUID
 * @returns {Promise<Object>} 처리 결과 객체
 */
export const kioskRental = async (gameId, userId) => {
  const { data, error } = await supabase.rpc('kiosk_rental', {
    p_game_id: gameId,
    p_user_id: userId
  });

  if (error) {
    console.error("Kiosk Rental Error:", error);
    return { success: false, message: error.message };
  }
  return data;
};

/**
 * 키오스크에서 예약된 게임을 수령 처리합니다.
 * 
 * @param {string} rentalId - 대여 기록 UUID
 * @returns {Promise<Object>} 처리 결과 객체
 */
export const kioskPickup = async (rentalId) => {
  const { data, error } = await supabase.rpc('kiosk_pickup', {
    p_rental_id: rentalId
  });

  if (error) {
    console.error("Kiosk Pickup Error:", error);
    return { success: false, message: error.message };
  }

  return data;
};

/**
 * 모든 사용자의 최근 포인트 거래 내역을 통합 조회합니다. (관리자용)
 * 
 * @param {number} [limit=50] - 조회할 최대 개수
 * @returns {Promise<Array>} 통합 포인트 거래 내역 배열
 */
export const fetchGlobalPointHistory = async (limit = 50) => {
  const { data, error } = await supabase
    .from('point_transactions')
    .select(`
  *,
  profiles: user_id(name, student_id)
    `)
    .order('created_at', { ascending: false })
    .limit(limit);

  if (error) {
    console.error("Global Point History Error:", error);
    return [];
  }
  return data;
};

/**
 * 포인트 보유량 기준 상위 사용자 목록을 조회합니다. (리더보드)
 * 
 * @param {number} [limit=10] - 조회할 최대 개수
 * @returns {Promise<Array>} 리더보드 데이터 배열
 */
export const fetchLeaderboard = async (limit = 10) => {
  const { data, error } = await supabase
    .from('profiles')
    .select('id, name, student_id, current_points')
    .order('current_points', { ascending: false })
    .limit(limit);

  if (error) {
    console.error("Leaderboard Error:", error);
    return [];
  }
  return data;
};

/**
 * 사용자의 계정을 탈퇴 처리합니다. (기존 데이터 보존 또는 삭제 정책에 따라 처리)
 * 
 * @param {string} userId - 탈퇴할 사용자 UUID
 * @returns {Promise<Object>} RPC 결과 객체
 */
export const withdrawAccount = async (userId) => {
  const { data, error } = await supabase.rpc('withdraw_user', {
    p_user_id: userId
  });

  if (error) {
    console.error("Withdraw Error:", error);
    throw error;
  }
  return data;
};

// [Kiosk] 15. 유저 포인트 조회 (Helper) -> Moved to top (line 806)
// [NEW] 중앙 집중식 로그 전송 함수 (RPC & JSONB 사용)
export const sendLog = async (gameId, actionType, details) => {
  try {
    // [FIX] 상세 정보를 JSON 객체로 구조화 (통계 분석 용이성)
    if (!(await hasSignedInSession())) return; // 비회원은 기록 권한이 없음 (위 hasSignedInSession 참고)
    const structuredDetails = typeof details === 'object' ? details : { value: details };

    await supabase.rpc('send_user_log', {
      p_game_id: gameId || null,
      p_action_type: actionType,
      p_details: structuredDetails
    });
  } catch (error) {
    console.warn("Logging failed:", error.message);
  }
};

// ==========================================
// [Admin] 18. 파손 신고 / 게임 신청 관리 [NEW]
// ==========================================

// 파손 신고 목록 조회
export const fetchDamageReports = async () => {
  const { data, error } = await supabase
    .from('damage_reports')
    .select(`
      *,
      profiles:user_id (name, student_id, phone)
    `)
    .order('created_at', { ascending: false });

  if (error) {
    console.error("파손 신고 로딩 실패:", error);
    return [];
  }
  return data;
};

// 파손 신고 상태 변경
export const updateDamageReportStatus = async (reportId, newStatus) => {
  const { error } = await supabase
    .from('damage_reports')
    .update({ status: newStatus })
    .eq('id', reportId);

  if (error) throw error;
};

// 게임 신청 목록 조회
export const fetchGameRequests = async () => {
  const { data, error } = await supabase
    .from('game_requests')
    .select(`
      *,
      profiles:user_id (name, student_id, phone)
    `)
    .order('created_at', { ascending: false });

  if (error) {
    console.error("게임 신청 로딩 실패:", error);
    return [];
  }
  return data;
};

// 게임 신청 상태 변경
export const updateGameRequestStatus = async (requestId, newStatus) => {
  const { error } = await supabase
    .from('game_requests')
    .update({ status: newStatus })
    .eq('id', requestId);

  if (error) throw error;
};

// ────────────────────────────────────────────────────────────────
// 외부 대여 신청 (Google Form → HOLD)
// ────────────────────────────────────────────────────────────────
export const fetchRentalRequests = async (
  statuses = ['needs_review', 'auto_confirmed', 'pending']
) => {
  const { data, error } = await supabase
    .from('rental_requests')
    .select('*')
    .in('status', statuses)
    .order('submitted_at', { ascending: false });
  if (error) throw error;
  return data;
};

export const confirmRentalRequest = (requestId, gameIds, pickupAt, durationDays) =>
  supabase.rpc('confirm_rental_request', {
    p_request_id: requestId,
    p_game_ids: gameIds,
    p_pickup_at: pickupAt,
    p_duration_days: durationDays,
  });

export const rejectRentalRequest = (requestId, reason) =>
  supabase.rpc('reject_rental_request', {
    p_request_id: requestId,
    p_reason: reason,
  });

// 관리자만 호출 가능 — GAS 공유 시크릿 초기 설정/교체용
export const setPrivateConfig = (key, value) =>
  supabase.rpc('set_private_config', { p_key: key, p_value: value });

/**
 * 게임 몇 개만 최신 상태로 다시 읽는다 (Realtime 변경 신호용, 2026-10-11).
 * 게임 한 건이 바뀔 때마다 접속자 전원이 get_games_with_rentals(전 게임 × 활성 대여 집계)를
 * 다시 부르던 것을, 바뀐 게임의 get_game_with_rentals 만 부르도록 줄인다.
 * 반환 형태는 fetchGames 의 원소와 같다 (db_available_count 포함). 하나라도 실패·없음이면 throw —
 * 호출부는 전체 목록 조회로 되돌아간다.
 *
 * @param {Array<number>} ids - 게임 ID 목록
 * @returns {Promise<Array>} 게임 객체 배열 (ids 순서)
 */
export const fetchGamesByIds = async (ids) => {
  const rows = await Promise.all(ids.map(async (id) => {
    const { data, error } = await supabase.rpc('get_game_with_rentals', { p_game_id: id });
    if (error) throw error;
    if (!data) throw new Error(`게임 ${id} 없음`);
    return data;
  }));
  return rows.map(game => {
    const gameRentals = Array.isArray(game.rentals) ? game.rentals : [];
    return { ...game, ...calculateGameStatus(game, gameRentals), db_available_count: game.available_count };
  });
};

/**
 * [Admin] DB 안 자동 작업(pg_cron) 상태 — 시스템 탭 「자동화 상태」 (읽기 전용)
 * GitHub Actions·Netlify 예약 함수는 DB에 기록이 없어 여기 안 나온다.
 * @returns {Promise<{available: boolean, window: number, jobs: Array, recent: Array}>}
 */
export const fetchCronStatus = async (limit = 20) => {
  const { data, error } = await supabase.rpc('admin_cron_status', { p_limit: limit });
  if (error) throw error;
  return data;
};

// 단체대여(HOLD) 수명주기 — 2026-10-11. 관리자 전용 RPC (database/20261011_rental_policy_hold_lifecycle.sql)
/** 신청 취소(반려와 구분). 열린 HOLD 전부 종료. 사유는 선택. → { success, closed_holds } | { success:false, message } */
export const cancelRentalRequest = (requestId, reason = null) =>
  supabase.rpc('cancel_rental_request', {
    p_request_id: requestId,
    p_reason: reason,
  });

/** 반납 처리 — 신청 단위로 한 번에 (부분 반납 없음). → { success, closed_holds, overdue_days } */
export const returnRentalRequest = (requestId) =>
  supabase.rpc('return_rental_request', { p_request_id: requestId });

/** 외부(단체) 대여 통계. 날짜는 'YYYY-MM-DD' (KST, 양끝 포함) */
export const fetchExternalRentalStats = async (startDate, endDate) => {
  const { data, error } = await supabase.rpc('get_external_rental_stats', {
    p_start_date: startDate,
    p_end_date: endDate,
  });
  if (error) throw error;
  return data;
};
