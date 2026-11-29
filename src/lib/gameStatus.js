/**
 * [CORE LOGIC] Game Status Calculation
 *
 * 이 함수는 게임의 재고, 대여 기록, 예약(찜) 정보를 바탕으로
 * 최종 상태(status)와 대여 정보(renter, dueDate 등)를 결정합니다.
 *
 * ⚠️ [SSOT] 점유 판정 공식은 서버의 count_active_occupancy() 와 반드시 같아야 합니다.
 *   RENT : 활성 전부
 *   DIBS : due_date > now  (30분 만료)
 *   HOLD : borrowed_at <= now + 7일  (단체대여 lookahead 창, 기한이 지나도 관리자가 반납 처리할 때까지 점유)
 *   OWNER: 활성 전부  (소유자 보관 — 주인이 가져감. 기한·연체 없음, 관리자 「돌아옴」까지 점유. 2026-11-29)
 * 이 중 HOLD 는 예전에 클라이언트에서 누락돼 있었습니다. 단체대여가 잡힌 게임이
 * "대여가능" 으로 표시되고, 실제로 찜하면 서버가 '재고가 없습니다' 로 거절하는
 * 불일치의 원인이었습니다. 공식을 바꿀 일이 있으면 서버 함수와 함께 고치세요.
 * (2026-10-11: HOLD 자동 종료 폐지 — due 조건 제거. 수령일(KST)부터는 「대여중」, 그 전은 「예약됨」)
 *
 * ⚠️ [PERFORMANCE] Race Condition 주의:
 * - 데이터 조회(fetchGameById)와 상태 계산(이 함수) 사이의 시간 차이로 인해
 *   brief inconsistency가 발생할 수 있습니다.
 * - 예: T0에 available_count=5 조회 → T1에 다른 사용자가 1개 대여 → T2에 여전히 5개로 표시
 * - 최종 판정은 언제나 서버 RPC 가 합니다. 이 계산은 표시용입니다.
 *
 * ⚠️ WARNING: 핵심 비즈니스 로직입니다. (Encapsulated)
 * 함부로 수정하지 마세요. (Do not modify without review)
 */

import { kstDayNumber } from './rentalDue';

// 단체대여(HOLD) 가 재고를 점유하기 시작하는 선행 기간 — 서버와 동일하게 7일
const HOLD_LOOKAHEAD_MS = 1000 * 60 * 60 * 24 * 7;
// HOLD 의 borrowed_at 은 수령 24시간 전으로 저장된다 (confirm_rental_request·ingest_rental_request)
const HOLD_PICKUP_OFFSET_MS = 1000 * 60 * 60 * 24;

// 단체가 이미 가져갔다고 보는지: 수령일(KST 달력) 00:00 부터
const isHoldPickedUp = (hold, now) =>
    kstDayNumber(now.getTime()) >= kstDayNumber(new Date(hold.borrowed_at).getTime() + HOLD_PICKUP_OFFSET_MS);

export const calculateGameStatus = (game, gameRentals) => {
    // 1. 유효한 예약(찜) / 대여 / 단체대여 기록 필터링
    const now = new Date();
    const openRentals = (gameRentals || []).filter(r => r && !r.returned_at);

    const activeDibs = openRentals.filter(r =>
        r.type === 'DIBS' && r.due_date && new Date(r.due_date) > now
    );
    const activeRents = openRentals.filter(r => r.type === 'RENT');
    const activeHolds = openRentals.filter(r => {
        if (r.type !== 'HOLD') return false;
        if (!r.borrowed_at) return false;
        const windowStart = new Date(now.getTime() + HOLD_LOOKAHEAD_MS);
        return new Date(r.borrowed_at) <= windowStart;
    });
    // 소유자 보관(OWNER): 점유만 하고 대여자·기한·연체 계산에는 넣지 않는다 (rentals 대신 ownerHolds 로 따로 준다)
    const ownerHolds = openRentals.filter(r => r.type === 'OWNER');
    const pickedUpHolds = activeHolds.filter(r => isHoldPickedUp(r, now));
    const upcomingHolds = activeHolds.filter(r => !isHoldPickedUp(r, now));

    // 2. 동적 재고 계산 (서버 공식과 동일)
    const occupiedCount = activeDibs.length + activeRents.length + activeHolds.length + ownerHolds.length;
    const totalQuantity = game.quantity ?? 1;
    const realAvailableCount = Math.max(0, totalQuantity - occupiedCount);

    // 예약성 점유(찜 + 수령 전 단체대여) — 상태 문구 판정에 함께 쓴다
    const reservedCount = activeDibs.length + upcomingHolds.length;
    // 실물이 나가 있는 점유(회원 대여 + 수령한 단체대여)
    const outCount = activeRents.length + pickedUpHolds.length;

    // 3. 초기값
    let status = '대여가능';
    let renter = null;
    let renterId = null;
    let dueDate = null;

    // [Step A] 정보 추출 (상태와 무관하게 대여자 정보를 모두 수집)
    const allRenterNames = [
        ...activeDibs.map(r => r.renter_name || r.profiles?.name),
        ...activeRents.map(r => r.renter_name || r.profiles?.name),
        ...activeHolds.map(r => r.renter_name || r.profiles?.name)
    ].filter(Boolean);

    renter = allRenterNames.join(', ');

    // 대표 대여자 ID (상세보기용, 찜 우선)
    // ⚠️ HOLD 는 user_id 가 없는 외부 단체 예약이므로 대표자로 삼지 않는다.
    //    GameDetail 의 '찜 취소' 버튼 노출 조건이 이 값에 의존한다.
    const representative = activeDibs[0] || activeRents[0];
    renterId = representative?.user_id;

    // 반납 예정일 추출 (가장 빠른 날짜) — 회원 찜·대여만. 단체대여는 연체 기준이 달라
    // (기한 다음 날부터 「단체 연체」) holdDueDate 로 따로 준다.
    const earliestDue = (rows) => rows
        .filter(r => r.due_date)
        .sort((a, b) => new Date(a.due_date) - new Date(b.due_date))[0]?.due_date ?? null;

    dueDate = earliestDue([...activeDibs, ...activeRents]);
    const holdDueDate = earliestDue(activeHolds);

    // [Step B] 최종 상태(Status) 결정
    // 00. 떠난 게임 — 부원 목록에는 안 나오고 상세 주소로만 열린다
    if (game.retired_at) {
        return {
            status: '동아리에 없음',
            adminStatus: '떠난 게임',
            available_count: 0,
            renter: null,
            renterId: null,
            dueDate: null,
            holdDueDate: null,
            active_rental_count: 0,
            rentals: [],
            ownerHolds: []
        };
    }

    // 0. 대여 불가(열람 전용 등) 우선 처리
    if (game.is_rentable === false) {
        return {
            status: '대여 불가', // 일반 사용자용 상태
            adminStatus: '대여 불가', // 관리자 전용 상태
            available_count: 0,
            renter: null,
            renterId: null,
            dueDate: null,
            holdDueDate: null,
            active_rental_count: 0,
            rentals: [],
            ownerHolds
        };
    }

    // 소유자 보관만으로 재고가 0이 된 경우 (다른 대여·예약 없음)
    const onlyOwnerHeld = realAvailableCount === 0 && ownerHolds.length > 0 && reservedCount === 0 && outCount === 0;

    // 1. 이용자(User)용 상태: 재고 우선
    if (realAvailableCount > 0) {
        status = '대여가능';
    } else if (onlyOwnerHeld) {
        status = '소유자 보관 중';
    } else if (reservedCount > 0 && outCount === 0) {
        status = '예약됨';
    } else {
        status = '대여중';
    }

    // 2. 관리자(Admin)용 상태: 조치(예약/대여) 우선
    let adminStatus = '대여가능';

    // [MOD] 재고가 0인 경우 품절(대여중) 처리
    if (realAvailableCount === 0) {
        if (onlyOwnerHeld) {
            adminStatus = '소유자 보관 중';
        } else if (reservedCount > 0 && outCount === 0) {
            adminStatus = '예약됨';
        } else {
            adminStatus = '대여중';
        }
    } else {
        // [MOD] 재고가 1개 이상 남아있는 경우
        // 소유자 보관만 있으면 「일부대여중」으로 치지 않는다 (빌려 간 사람이 없다)
        if (occupiedCount - ownerHolds.length > 0) {
            adminStatus = '일부대여중'; // 재고가 남아있으나 빌려간/예약한 사람이 있는 경우
        } else {
            adminStatus = '대여가능';
        }
    }

    return {
        status, // 일반 사용자용 상태
        adminStatus, // 관리자 전용 상태
        available_count: realAvailableCount,
        renter,
        renterId,
        dueDate,
        holdDueDate,
        active_rental_count: activeRents.length,
        // 유효한 찜/대여/단체대여만 반환 (관리자 화면이 점유 사유를 볼 수 있어야 한다)
        rentals: [...activeDibs, ...activeRents, ...activeHolds],
        // 소유자 보관 건 — 관리자 「돌아옴」·「떠난 게임으로」 버튼용
        ownerHolds
    };
};
