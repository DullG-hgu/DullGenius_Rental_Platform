import React, { useState, useEffect, useRef } from 'react';
import { fetchMyRentals, fetchUserPoints, fetchPointHistory, withdrawAccount, cancelDibsGame, fetchMyRentalHistory } from '../api';
import MyEventsCard from '../event/MyEventsCard';
import { Link, useNavigate } from 'react-router-dom';
import { useAuth } from '../contexts/AuthContext';
import MyQuizCard from '../fun/quiz/MyQuizCard';
import { isMurder, TierQuickPlace } from '../fun/tier/tierConnect';
import { useMyTier } from '../fun/tier/tierStore';
import MyReviewsCard from './MyReviewsCard';
import { useGameData } from '../contexts/GameDataContext';
import { useToast } from '../contexts/ToastContext';
import { supabase } from '../lib/supabaseClient';
import { formatVersion } from '../lib/appUpdate';
import { rentalDDayLabel } from '../lib/rentalDue';
import { userMessage } from '../lib/userMessage';
import ConfirmModal from './ConfirmModal';

const RENTAL_HISTORY_DATE_ANOMALY_LABELS = {
  MISSING_BORROWED_AT: "대여 시각 없음",
  MISSING_RETURNED_AT: "반납 시각 없음",
  INVALID_BORROWED_AT: "대여 시각 형식 오류",
  INVALID_RETURNED_AT: "반납 시각 형식 오류",
  RETURNED_BEFORE_BORROWED: "반납 시각이 대여보다 빠름",
};

const MyPage = () => {
  const { user, profile, loading: authLoading, refreshProfile, logout } = useAuth(); // [NEW]
  const navigate = useNavigate();
  const { showToast } = useToast(); // [NEW]
  const { games, refreshGames } = useGameData(); // 찜 취소 후 전역 목록 갱신 · 머더 판별
  const { mine: myTier } = useMyTier(user?.id);
  const [tierOpenFor, setTierOpenFor] = useState(null); // 반납한 머더 「티어에 올리기」 펼친 대여 id

  const [rentals, setRentals] = useState([]);
  const [rentalHistory, setRentalHistory] = useState([]);
  const [pointHistory, setPointHistory] = useState([]);
  const [currentPoints, setCurrentPoints] = useState(0);
  const [rentalHistoryError, setRentalHistoryError] = useState(null);
  const [loading, setLoading] = useState(true);
  const [historyOpen, setHistoryOpen] = useState(false);
  const [pointsOpen, setPointsOpen] = useState(false);
  const [videoModalOpen, setVideoModalOpen] = useState(false);
  const [videoId, setVideoId] = useState(null);
  const loadRequestRef = useRef(0);
  const previousUserIdRef = useRef(null);

  // [PW] 비밀번호 변경 상태
  const [pwForm, setPwForm] = useState({ currentPw: '', newPw: '', confirmPw: '' });
  const [pwLoading, setPwLoading] = useState(false);
  const [pwOpen, setPwOpen] = useState(false);

  // [NEW] 유튜브 ID 추출
  const getYoutubeId = (url) => {
    if (!url) return null;
    const regExp = /^.*(youtu.be\/|v\/|u\/\w\/|embed\/|watch\?v=|&v=)([^#&?]*).*/;
    const match = url.match(regExp);
    return (match && match[2].length === 11) ? match[2] : null;
  };

  const openVideo = (url) => {
    const vid = getYoutubeId(url);
    if (vid) {
      setVideoId(vid);
      setVideoModalOpen(true);
    } else {
      window.open(url, '_blank');
    }
  };

  // Profile 정보 사용 (Smart Fallback)
  const userName = profile?.name || "로딩 중...";
  const studentId = profile?.student_id || user?.email?.split('@')[0] || "-";
  const userPhone = profile?.phone || "-";


  useEffect(() => {
    // 비로그인 시 리다이렉트
    if (!authLoading && !user) {
      showToast("로그인이 필요합니다.", { type: "warning" });
      navigate("/login");
    }
    // showToast는 ToastContext에서 useCallback으로 안정적이므로 의존성 제외
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [user, authLoading, navigate]);

  useEffect(() => {
    const requestId = ++loadRequestRef.current;
    let cancelled = false;
    const isCurrentRequest = () => !cancelled && requestId === loadRequestRef.current;
    const nextUserId = user?.id || null;
    const userChanged = previousUserIdRef.current !== nextUserId;
    previousUserIdRef.current = nextUserId;

    if (userChanged) {
      setRentals([]);
      setRentalHistory([]);
      setRentalHistoryError(null);
      setPointHistory([]);
      setCurrentPoints(0);
    }

    const loadData = async () => {
      // 로그인이 안 되어 있거나 user 객체가 없으면 중단
      if (!user) {
        setLoading(false);
        return;
      }

      setLoading(true);
      try {
        // [SECURITY] userId 파라미터 제거, server의 auth.uid() 사용
        // Promise.allSettled — 한쪽 실패가 나머지 데이터 로드를 막지 않도록
        const [rentalsRes, pointsRes, historyRes, rentalHistoryRes] = await Promise.allSettled([
          fetchMyRentals(),
          fetchUserPoints(),
          fetchPointHistory(),
          fetchMyRentalHistory()
        ]);

        if (!isCurrentRequest()) return;

        if (rentalsRes.status === "fulfilled") setRentals(rentalsRes.value);
        else console.error("❌ [MyPage] Rental fetch error:", rentalsRes.reason);

        if (pointsRes.status === "fulfilled") setCurrentPoints(pointsRes.value);
        if (historyRes.status === "fulfilled") setPointHistory(historyRes.value || []);

        if (rentalHistoryRes.status === "fulfilled") {
          setRentalHistory(rentalHistoryRes.value);
          setRentalHistoryError(null);
        } else {
          console.error("❌ [MyPage] Rental history fetch error:", rentalHistoryRes.reason);
          setRentalHistoryError("대여 이력을 불러오지 못했습니다. 잠시 후 다시 시도해주세요.");
        }

      } catch (e) {
        console.error("❌ [MyPage] Fetch failed:", e);
      } finally {
        if (isCurrentRequest()) setLoading(false);
      }
    };

    loadData();

    return () => {
      cancelled = true;
    };
  }, [user]);

  // [PW] 비밀번호 변경 처리
  const handleChangePassword = async (e) => {
    e.preventDefault();
    const { currentPw, newPw, confirmPw } = pwForm;
    if (!currentPw || !newPw || !confirmPw) return showToast("비밀번호를 모두 입력해주세요.", { type: "warning" });
    if (newPw !== confirmPw) return showToast("비밀번호가 일치하지 않습니다.", { type: "warning" });
    if (newPw.length < 6) return showToast("비밀번호는 최소 6자리 이상이어야 합니다.", { type: "warning" });

    setPwLoading(true);
    try {
      // 현재 비밀번호 확인은 서버(Auth 설정 require_current_password)가 한다.
      // 로그인된 기기를 잠깐 손에 넣은 사람이 비밀번호를 바꿔 계정을 가져가지 못하게.
      const { error } = await supabase.auth.updateUser({ password: newPw, current_password: currentPw });
      if (error) throw error;
      showToast("비밀번호가 변경되었습니다.", { type: "success" });
      setPwForm({ currentPw: '', newPw: '', confirmPw: '' });
      setPwOpen(false);
    } catch (err) {
      // 2026-12-03 운영 실측: 틀리면 current_password_invalid, 비우면 current_password_required (메시지는 둘 다 같은 영문)
      const wrongCurrent = ['current_password_invalid', 'current_password_required'].includes(err?.code);
      showToast(wrongCurrent ? "현재 비밀번호가 올바르지 않습니다." : getAuthErrorMessage(err), { type: "error" });
    } finally {
      setPwLoading(false);
    }
  };

  // 확인 대화상자 (네이티브 confirm 은 모바일 브라우저의 대화상자 차단에 걸리면 조용히 실패한다)
  // { title, message, confirmText, type, onConfirm }. 확인이 다음 단계를 열 수 있으므로
  // 닫기는 자기 자신이 아직 떠 있을 때만 지운다 (ConfirmModal 은 onConfirm 직후 onClose 를 부른다).
  const [confirmState, setConfirmState] = useState(null);
  const closeConfirm = (shown) => setConfirmState(cur => (cur === shown ? null : cur));

  // [NEW] 회원 탈퇴 처리 — 두 번 확인
  const handleWithdraw = () => {
    if (!user) return;
    setConfirmState({
      title: "회원 탈퇴",
      message: "정말로 탈퇴하시겠습니까?\n계정은 비활성화되지만, 동아리 운영을 위해 대여 기록과 기본 정보는 보존됩니다.",
      confirmText: "탈퇴 진행",
      type: "warning",
      onConfirm: () => setConfirmState({
        title: "마지막 확인",
        message: "재가입하더라도 이전 대여 기록이나 포인트는 연동되지 않습니다.\n그래도 진행하시겠습니까?",
        confirmText: "탈퇴",
        type: "danger",
        onConfirm: withdraw,
      }),
    });
  };

  const withdraw = async () => {
    try {
      const result = await withdrawAccount(user.id);
      if (result.success) {
        showToast("그동안 이용해 주셔서 감사합니다. 회원 탈퇴가 완료되었습니다.", { type: "success" });
        await logout(); // 로그아웃 처리
        navigate("/");  // 홈으로 이동
      } else {
        showToast(result.message || "탈퇴 처리 중 오류가 발생했습니다.", { type: "error" });
      }
    } catch (e) {
      console.error("Withdrawal error:", e);
      showToast("서버 오류로 탈퇴를 처리할 수 없습니다.", { type: "error" });
    }
  };

  // [NEW] 찜 취소 처리. 중복 클릭 방지를 위해 처리 중인 gameId set 유지
  const [cancelingIds, setCancelingIds] = useState(() => new Set());
  const handleCancelDibs = (gameId, gameName) => {
    if (cancelingIds.has(gameId)) return;
    setConfirmState({
      title: "찜 취소",
      message: `'${gameName}' 찜을 취소하시겠습니까?`,
      confirmText: "찜 취소",
      cancelText: "유지",
      type: "warning",
      onConfirm: () => cancelDibs(gameId),
    });
  };

  const cancelDibs = async (gameId) => {
    if (cancelingIds.has(gameId)) return;
    setCancelingIds(prev => {
      const next = new Set(prev);
      next.add(gameId);
      return next;
    });
    try {
      const result = await cancelDibsGame(gameId, user.id);
      if (result.success) {
        showToast("찜이 취소되었습니다.");
        // [FIX] gameId 만으로 거르면 같은 게임의 '대여중' 기록까지 화면에서 사라진다.
        //       취소된 것은 찜(DIBS) 뿐이므로 타입까지 확인한다.
        setRentals(prev => prev.filter(r => !(r.gameId === gameId && r.type === 'DIBS')));
        refreshGames({ gamesOnly: true });
      } else {
        showToast(result.message || "취소 실패", { type: "error" });
      }
    } catch (e) {
      showToast(userMessage(e, "찜을 취소하지 못했어요. 연결 상태를 확인하고 다시 시도해 주세요."), { type: "error" });
    } finally {
      setCancelingIds(prev => {
        const next = new Set(prev);
        next.delete(gameId);
        return next;
      });
    }
  };

  // 로딩 중일 때
  if (authLoading) return <div style={{ padding: "50px", textAlign: "center" }}>인증 정보 확인 중...</div>;

  return (
    <div className="mypage-container" style={styles.container}>
      {/* 상단 네비게이션 */}
      <div style={{ marginBottom: "20px" }}>
        <Link to="/" style={styles.backLink}>← 메인으로 돌아가기</Link>
      </div>

      <h2 style={styles.pageTitle}>마이페이지</h2>

      {/* 1. 정보 일람 섹션 */}
      <section style={styles.card}>
        <h3 style={styles.sectionTitle}>내 정보</h3>
        <div style={styles.infoGrid}>
          <InfoItem label="이름" value={userName} />
          <InfoItem label="학번" value={studentId} />
          <InfoItem label="연락처" value={userPhone} />

          {/* [NEW] 가입 학기 표시 및 수정 */}
          <SemesterItem
            semester={profile?.joined_semester}
            isFixed={profile?.is_semester_fixed}
            onUpdate={refreshProfile} // Context 갱신 함수 전달
          />

          <div style={{ display: "flex", flexDirection: "column", gap: "5px" }}>
            <span style={{ fontSize: "0.85em", color: "var(--dg-sub)" }}>보유 포인트</span>
            <span style={{ fontSize: "1.5em", fontWeight: "bold", color: "var(--dg-primary)" }}>{currentPoints.toLocaleString()} P</span>
          </div>
        </div>
        <div style={styles.infoNote}>
          * 가입 학기는 최초 1회만 수정 가능합니다.
          <br />
          * 정보 수정이 필요한 경우 덜지니어스 임원진에게 문의해주세요.
        </div>

        {/* 비밀번호 변경 */}
        <div style={{ marginTop: "15px", borderTop: "1px solid var(--dg-line)", paddingTop: "12px" }}>
          <button
            onClick={() => setPwOpen(v => !v)}
            style={styles.pwToggleBtn}
          >
            비밀번호 변경
          </button>
          {pwOpen && (
            <form onSubmit={handleChangePassword} style={{ display: "flex", flexDirection: "column", gap: "10px", marginTop: "12px" }}>
              <input
                type="password"
                placeholder="현재 비밀번호"
                autoComplete="current-password"
                aria-label="현재 비밀번호"
                value={pwForm.currentPw}
                onChange={e => setPwForm(p => ({ ...p, currentPw: e.target.value }))}
                style={styles.pwInput}
              />
              <input
                type="password"
                placeholder="새 비밀번호 (최소 6자리)"
                autoComplete="new-password"
                aria-label="새 비밀번호"
                value={pwForm.newPw}
                onChange={e => setPwForm(p => ({ ...p, newPw: e.target.value }))}
                style={styles.pwInput}
              />
              <input
                type="password"
                placeholder="새 비밀번호 확인"
                autoComplete="new-password"
                aria-label="새 비밀번호 확인"
                value={pwForm.confirmPw}
                onChange={e => setPwForm(p => ({ ...p, confirmPw: e.target.value }))}
                style={styles.pwInput}
              />
              <button type="submit" style={styles.pwBtn} disabled={pwLoading}>
                {pwLoading ? "변경 중..." : "변경하기"}
              </button>
            </form>
          )}
        </div>
      </section>


      {/* 1.5. 내 행사 신청 (있을 때만 노출) */}
      <MyEventsCard />

      {/* 1.6. 보드게임 성향검사 — 내 최신 결과 + 리뷰 옆 배지 공개 스위치 */}
      <section style={{ ...styles.card, marginTop: "20px" }}>
        <h3 style={styles.sectionTitle}>보드게임 성향</h3>
        <MyQuizCard />
      </section>

      {/* 1.7. 내가 쓴 리뷰 */}
      <section style={{ ...styles.card, marginTop: "20px" }}>
        <h3 style={styles.sectionTitle}>내가 쓴 리뷰</h3>
        <MyReviewsCard userId={user?.id} />
      </section>

      {/* 2. 대여 현황 섹션 */}
      <section style={{ ...styles.card, marginTop: "20px" }}>
        <h3 style={styles.sectionTitle}>빌려둔 보드게임 (현재 대여 중)</h3>

        {loading ? (
          <div style={{ padding: "20px", textAlign: "center", color: "var(--dg-sub)" }}>로딩 중...</div>
        ) : rentals.length === 0 ? (
          <div style={styles.emptyState}>
            <p>현재 대여 중인 게임이 없습니다.</p>
            <Link to="/">
              <button style={styles.goRentBtn}>게임 구경하러 가기</button>
            </Link>
          </div>
        ) : (
          <div style={styles.rentalList}>
            {rentals.map((item) => {
              // 1. D-Day / 시간 계산 logic
              const dDayStr = getDDayString(item.dueDate, item.type);

              // 2. 뱃지 색상 및 텍스트 결정
              let badgeColor = "var(--dg-ok)"; // 기본 초록
              let typeLabel = "대여중";

              if (item.type === 'DIBS') {
                typeLabel = "찜";
                badgeColor = "var(--dg-warn)"; // 찜은 항상 주황
                if (dDayStr.includes("만료")) badgeColor = "var(--dg-danger)"; // 시간 초과시 빨강
              } else {
                // RENT
                if (dDayStr === "오늘 반납") badgeColor = "var(--dg-warn)";
                if (dDayStr.includes("연체")) badgeColor = "var(--dg-danger)";
              }

              return (
                <div key={item.rentalId} style={styles.rentalItem}>
                  <div style={styles.rentalInfo}>
                    <div style={styles.gameName}>
                      {item.gameName}
                      
                    </div>
                    <div style={styles.rentalDate}>{item.type === 'DIBS' ? '찜한 시각' : '대여일'}: {formatDate(item.borrowedAt)}</div>

                    {/* [NEW] 스마트 뱃지 (작게) */}
                    <div style={{ display: "flex", gap: "5px", marginTop: "5px" }}>
                      {item.videoUrl && (
                        <button
                          onClick={() => openVideo(item.videoUrl)}
                          style={{ padding: "4px 8px", borderRadius: "12px", border: "1px solid var(--dg-danger)", background: "white", color: "var(--dg-danger)", cursor: "pointer", fontSize: "0.75em", fontWeight: "bold" }}
                        >
                          가이드
                        </button>
                      )}
                      {item.manualUrl && (
                        <button
                          onClick={() => window.open(item.manualUrl, '_blank')}
                          style={{ padding: "4px 8px", borderRadius: "12px", border: "1px solid var(--dg-primary)", background: "white", color: "var(--dg-primary)", cursor: "pointer", fontSize: "0.75em", fontWeight: "bold" }}
                        >
                          룰북
                        </button>
                      )}
                      {item.type === 'DIBS' && (
                        (() => {
                          const isCanceling = cancelingIds.has(item.gameId);
                          return (
                            <button
                              onClick={() => handleCancelDibs(item.gameId, item.gameName)}
                              disabled={isCanceling}
                              style={{ padding: "4px 8px", borderRadius: "12px", border: "1px solid var(--dg-danger)", background: "white", color: "var(--dg-danger)", cursor: isCanceling ? "wait" : "pointer", fontSize: "0.75em", fontWeight: "bold", opacity: isCanceling ? 0.6 : 1 }}
                            >
                              {isCanceling ? "처리 중..." : "찜 취소"}
                            </button>
                          );
                        })()
                      )}
                    </div>
                  </div>
                  <div style={styles.rentalStatus}>
                    <div style={{ ...styles.dDayBadge, backgroundColor: badgeColor }}>
                      {typeLabel}
                    </div>
                    <div style={styles.dueDateText}>
                      {dDayStr}
                    </div>
                  </div>
                </div>
              );
            })}
          </div>
        )}
      </section>

      {/* 2-a. 내 보드게임 취향 (이상형 월드컵 기록, 본인만 봄) */}
      <Link to="/play/me" style={{ ...styles.card, marginTop: "20px", display: "flex", justifyContent: "space-between", alignItems: "center", textDecoration: "none", color: "inherit" }}>
        <span>
          <strong style={{ display: "block", fontSize: "1.05em", color: "var(--dg-ink)" }}>내 보드게임 취향</strong>
          <span style={{ fontSize: "0.85em", color: "var(--dg-sub)" }}>이상형 월드컵에서 고른 기록으로 보는 내 취향</span>
        </span>
        <span aria-hidden="true">→</span>
      </Link>

      {/* 2-b. 과거 대여 이력 섹션 */}
      <section style={{ ...styles.card, marginTop: "20px" }}>
        <h3
          style={{ ...styles.sectionTitle, cursor: "pointer", userSelect: "none", display: "flex", justifyContent: "space-between", alignItems: "center" }}
          onClick={() => setHistoryOpen(v => !v)}
        >
          <span>과거 대여 이력 (최근 30건)</span>
          <span style={{ fontSize: "0.85em", color: "var(--dg-sub)" }}>{historyOpen ? "▲" : "▼"}</span>
        </h3>
        {historyOpen && (loading ? (
          <div style={{ padding: "20px", textAlign: "center", color: "var(--dg-sub)" }}>로딩 중...</div>
        ) : rentalHistoryError && rentalHistory.length === 0 ? (
          <div style={{ padding: "20px", textAlign: "center", color: "var(--dg-danger)" }}>
            {rentalHistoryError}
          </div>
        ) : rentalHistory.length === 0 ? (
          <div style={{ padding: "20px", textAlign: "center", color: "var(--dg-sub)" }}>
            아직 반납한 게임이 없습니다.
          </div>
        ) : (
          <>
            {rentalHistoryError && (
              <div style={{ padding: "8px 12px", marginBottom: "8px", color: "var(--dg-warn)", background: "#fcf8e3", border: "1px solid #faebcc", borderRadius: "8px", fontSize: "0.85em" }}>
                {rentalHistoryError} 이전에 불러온 이력을 표시하고 있습니다.
              </div>
            )}
            <div style={{ display: "flex", flexDirection: "column", gap: "8px" }}>
              {rentalHistory.map((item) => {
                const isLost = item.closureStatus === 'LOST';
                const isUnknownClosure = item.closureStatus !== 'LOST' && item.closureStatus !== 'RETURNED';
                const closureLabel = isLost ? '분실처리' : isUnknownClosure ? '상태 확인 필요' : '반납완료';
                const historyGame = games.find((g) => String(g.id) === String(item.gameId));
                const canTier = !isLost && isMurder(historyGame);
                const placedTier = canTier ? myTier.placements[String(item.gameId)] : null;

                return (
                  <div key={item.rentalId}>
                  <div style={{
                    display: "flex", justifyContent: "space-between", alignItems: "center",
                    padding: "10px 12px", background: "var(--dg-bg)", borderRadius: "8px",
                    border: "1px solid var(--dg-line)"
                  }}>
                    <div>
                      <div style={{ fontWeight: "bold", color: "var(--dg-ink)", fontSize: "0.95em" }}>
                        {item.gameName}
                      </div>
                      <div style={{ fontSize: "0.8em", color: item.dateAnomaly ? "var(--dg-danger)" : "var(--dg-sub)", marginTop: "2px" }}>
                        {item.dateAnomaly
                          ? (RENTAL_HISTORY_DATE_ANOMALY_LABELS[item.dateAnomalyReason] || "대여·반납 시각 확인 필요")
                          : `${formatDate(item.borrowedAt)} → ${formatDate(item.returnedAt)}`}
                      </div>
                      {canTier && (
                        <button type="button" className="tier-history-btn"
                          onClick={() => setTierOpenFor((v) => (v === item.rentalId ? null : item.rentalId))}>
                          {placedTier ? `내 티어 ${placedTier} · 바꾸기` : '티어에 올리기'}
                        </button>
                      )}
                    </div>
                    <span style={{
                      fontSize: "0.75em", padding: "3px 8px", borderRadius: "10px",
                      background: isLost ? "#fdecea" : isUnknownClosure ? "#fcf8e3" : "var(--dg-line)",
                      color: isLost ? "var(--dg-danger)" : isUnknownClosure ? "var(--dg-warn)" : "var(--dg-sub)",
                      fontWeight: "bold"
                    }}>
                      {closureLabel}
                    </span>
                  </div>
                  {tierOpenFor === item.rentalId && historyGame && (
                    <TierQuickPlace game={historyGame} title={`「${item.gameName}」 해본 머더로 올리기`} />
                  )}
                  </div>
                );
              })}
            </div>
          </>
        ))}
      </section>

      {/* 3. 포인트 내역 섹션 */}
      <section style={{ ...styles.card, marginTop: "20px" }}>
        <h3
          style={{ ...styles.sectionTitle, cursor: "pointer", userSelect: "none", display: "flex", justifyContent: "space-between", alignItems: "center" }}
          onClick={() => setPointsOpen(v => !v)}
        >
          <span>포인트 적립 내역</span>
          <span style={{ fontSize: "0.85em", color: "var(--dg-sub)" }}>{pointsOpen ? "▲" : "▼"}</span>
        </h3>
        {pointsOpen && (pointHistory.length === 0 ? (
          <div style={{ padding: "20px", textAlign: "center", color: "var(--dg-sub)" }}>아직 포인트 내역이 없습니다. 동아리 활동을 해보세요!</div>
        ) : (
          <div style={{ display: "flex", flexDirection: "column", gap: "10px" }}>
            {pointHistory.map((item) => (
              <div key={item.id} style={{ display: "flex", justifyContent: "space-between", alignItems: "center", padding: "10px", borderBottom: "1px solid var(--dg-line)" }}>
                <div>
                  <div style={{ fontWeight: "bold", color: "var(--dg-ink)" }}>{item.reason}</div>
                  <div style={{ fontSize: "0.8em", color: "var(--dg-sub)" }}>{formatDate(item.created_at)}</div>
                </div>
                <div style={{ fontWeight: "bold", color: item.amount > 0 ? "var(--dg-ok)" : "var(--dg-danger)" }}>
                  {item.amount > 0 ? "+" : ""}{item.amount} P
                </div>
              </div>
            ))}
          </div>
        ))}
      </section>

      {/* 5. 회원 탈퇴 섹션 */}
      <div style={styles.withdrawalSection}>
        <button
          onClick={handleWithdraw}
          style={styles.withdrawalBtn}
        >
          회원 탈퇴하기
        </button>
      </div>

      {/* 문제 신고 시 어느 빌드인지 확인용 */}
      <div style={{ textAlign: "center", marginTop: "16px", fontSize: "0.75em", color: "var(--dg-sub)" }}>{formatVersion()}</div>

      {/* [NEW] 유튜브 모달 */}
      {
        videoModalOpen && (
          <div style={{ position: "fixed", top: 0, left: 0, width: "100%", height: "100%", background: "rgba(0,0,0,0.8)", display: "flex", alignItems: "center", justifyContent: "center", zIndex: 9999 }} onClick={() => setVideoModalOpen(false)}>
            <div style={{ position: "relative", width: "90%", maxWidth: "800px", aspectRatio: "16/9", background: "black" }}>
              <iframe
                width="100%"
                height="100%"
                src={`https://www.youtube.com/embed/${videoId}?autoplay=1`}
                title="YouTube video player"
                frameBorder="0"
                allow="accelerometer; autoplay; clipboard-write; encrypted-media; gyroscope; picture-in-picture"
                allowFullScreen
              ></iframe>
              <button
                onClick={(e) => { e.stopPropagation(); setVideoModalOpen(false); }}
                style={{ position: "absolute", top: "-40px", right: "0", background: "none", border: "none", color: "white", fontSize: "2em", cursor: "pointer" }}
              >
                &times;
              </button>
            </div>
          </div>
        )
      }

      <ConfirmModal
        isOpen={!!confirmState}
        onClose={() => closeConfirm(confirmState)}
        onConfirm={() => confirmState?.onConfirm()}
        title={confirmState?.title}
        message={confirmState?.message || ""}
        confirmText={confirmState?.confirmText}
        cancelText={confirmState?.cancelText}
        type={confirmState?.type}
      />
    </div >
  );
};

// 작은 정보 아이템 컴포넌트
const InfoItem = ({ label, value }) => (
  <div style={{ display: "flex", flexDirection: "column", gap: "5px" }}>
    <span style={{ fontSize: "0.85em", color: "var(--dg-sub)" }}>{label}</span>
    <span style={{ fontSize: "1.1em", fontWeight: "bold", color: "var(--dg-ink)" }}>{value || "-"}</span>
  </div>
);

// 날짜 계산 헬퍼 함수들
// 날짜 계산 헬퍼 함수들
const getDDayString = (dueDateString, type = 'RENT') => {
  if (!dueDateString) return "-";
  const now = new Date();
  const due = new Date(dueDateString);
  const diffTime = due - now;

  // [DIBS] 분 단위 카운트다운
  if (type === 'DIBS') {
    const diffMinutes = Math.ceil(diffTime / (1000 * 60));
    if (diffMinutes < 0) return "시간 만료 (자동취소)";
    return `${diffMinutes}분 남음`;
  }

  // [RENT] 일 단위 D-Day — KST 달력 기준 (키오스크 마감 00:00 = 전날 밤 12시)
  return rentalDDayLabel(dueDateString, now);
};

const formatDate = (dateString) => {
  if (!dateString) return "";
  const date = new Date(dateString);
  if (Number.isNaN(date.getTime())) return "날짜 확인 필요";
  // 오늘 날짜면 시간만 표시? 아니면 그냥 날짜+시간
  // 심플하게: "1. 28. (18:30)" 포맷
  const Month = date.getMonth() + 1;
  const Day = date.getDate();
  const Hour = String(date.getHours()).padStart(2, '0');
  const Min = String(date.getMinutes()).padStart(2, '0');
  return `${Month}. ${Day}. (${Hour}:${Min})`;
};

import { updateMySemester } from '../api';
import { DEFAULT_SEMESTER, getAuthErrorMessage } from '../constants'; // [NEW]

// [NEW] 학기 수정 컴포넌트
const SemesterItem = ({ semester, isFixed, onUpdate }) => {
  const [editing, setEditing] = useState(false);
  const [tempSemester, setTempSemester] = useState(semester || DEFAULT_SEMESTER);
  const [confirmOpen, setConfirmOpen] = useState(false);
  const { showToast } = useToast();

  useEffect(() => {
    if (semester) setTempSemester(semester);
  }, [semester]);

  const handleSave = async () => {
    try {
      await updateMySemester(tempSemester);
      showToast("가입 학기가 저장되었습니다.", { type: "success" });
      setEditing(false);
      await onUpdate(); // 부모 갱신 요청 (refreshProfile)
    } catch (e) {
      showToast(userMessage(e, "가입 학기를 저장하지 못했어요. 잠시 후 다시 시도해 주세요."), { type: "error" });
    }
  };

  if (!isFixed && !editing) {
    // 아직 확정 안됨 -> 수정 버튼 노출
    return (
      <div style={{ display: "flex", flexDirection: "column", gap: "5px" }}>
        <span style={{ fontSize: "0.85em", color: "var(--dg-sub)" }}>가입 학기 (미확정)</span>
        <div style={{ display: 'flex', alignItems: 'center', gap: '10px' }}>
          <span style={{ fontSize: "1.1em", fontWeight: "bold", color: "var(--dg-warn)" }}>{semester || "-"}</span>
          <button onClick={() => setEditing(true)} style={{ ...styles.miniBtn, background: 'var(--dg-warn)' }}>수정/확정</button>
        </div>
      </div>
    );
  }

  if (editing) {
    // 수정 모드
    return (
      <div style={{ display: "flex", flexDirection: "column", gap: "5px" }}>
        <span style={{ fontSize: "0.85em", color: "var(--dg-sub)" }}>가입 학기 입력</span>
        <div style={{ display: 'flex', alignItems: 'center', gap: '5px' }}>
          <input
            type="text"
            value={tempSemester}
            onChange={(e) => setTempSemester(e.target.value)}
            placeholder="예: 2025-1"
            style={{ padding: '5px', width: '80px', border: '1px solid var(--dg-line)', borderRadius: '4px' }}
          />
          <button onClick={() => setConfirmOpen(true)} style={{ ...styles.miniBtn, background: 'var(--dg-ok)' }}>저장</button>
          <button onClick={() => setEditing(false)} style={{ ...styles.miniBtn, background: 'var(--dg-sub)' }}>취소</button>
        </div>
        <ConfirmModal
          isOpen={confirmOpen}
          onClose={() => setConfirmOpen(false)}
          onConfirm={handleSave}
          title="가입 학기 확정"
          message={`${tempSemester}학기로 확정하시겠습니까?\n저장 후에는 수정할 수 없습니다.`}
          confirmText="확정"
          type="warning"
        />
      </div>
    );
  }

  // 확정됨
  return (
    <div style={{ display: "flex", flexDirection: "column", gap: "5px" }}>
      <span style={{ fontSize: "0.85em", color: "var(--dg-sub)" }}>가입 학기</span>
      <span style={{ fontSize: "1.1em", fontWeight: "bold", color: "var(--dg-ink)" }}>{semester}</span>
    </div>
  );
};

// 스타일 객체
const styles = {
  container: { maxWidth: "600px", margin: "0 auto", padding: "20px", color: "var(--dg-ink)" },
  backLink: { textDecoration: "none", color: "var(--dg-sub)", fontSize: "0.9em", fontWeight: "bold" },
  pageTitle: { fontSize: "1.8em", marginBottom: "25px", color: "var(--dg-ink)" },

  card: { background: "white", padding: "25px", borderRadius: "15px", border: "1px solid var(--dg-line)" },
  sectionTitle: { margin: "0 0 20px 0", fontSize: "1.2em", color: "var(--dg-ink)", borderBottom: "1px solid var(--dg-line)", paddingBottom: "10px" },

  infoGrid: { display: "grid", gridTemplateColumns: "repeat(2, 1fr)", gap: "15px" },
  infoNote: { marginTop: "20px", fontSize: "0.8em", color: "var(--dg-sub)", textAlign: "right" },

  miniBtn: { minHeight: "36px", padding: "4px 12px", color: "white", border: "none", borderRadius: "4px", cursor: "pointer", fontSize: "0.8em", fontWeight: "bold" },

  emptyState: { textAlign: "center", padding: "30px 0", color: "var(--dg-sub)" },
  goRentBtn: { padding: "10px 20px", background: "var(--dg-primary)", color: "white", border: "none", borderRadius: "20px", marginTop: "15px", cursor: "pointer", fontWeight: "bold" },

  rentalList: { display: "flex", flexDirection: "column", gap: "15px" },
  rentalItem: { display: "flex", justifyContent: "space-between", alignItems: "center", padding: "15px", background: "var(--dg-bg)", borderRadius: "10px", border: "1px solid var(--dg-line)" },
  rentalInfo: { display: "flex", flexDirection: "column", gap: "5px" },
  gameName: { fontWeight: "bold", fontSize: "1.1em", color: "var(--dg-ink)" },
  rentalDate: { fontSize: "0.85em", color: "var(--dg-sub)" },

  rentalStatus: { display: "flex", flexDirection: "column", alignItems: "flex-end", gap: "5px" },
  dDayBadge: { padding: "5px 10px", borderRadius: "15px", color: "white", fontSize: "0.85em", fontWeight: "bold" },
  dueDateText: { fontSize: "0.8em", color: "var(--dg-danger)", fontWeight: "bold" },

  // [NEW] 회원 탈퇴 섹션 스타일
  withdrawalSection: { marginTop: "40px", paddingTop: "20px", borderTop: "1px solid var(--dg-line)", textAlign: "center" },
  withdrawalBtn: { background: "none", border: "none", color: "var(--dg-sub)", fontSize: "0.85em", textDecoration: "underline", cursor: "pointer", padding: "10px" },

  pwInput: { padding: "10px", border: "1px solid var(--dg-line)", borderRadius: "10px", fontSize: "1em", minHeight: "44px" },
  pwBtn: { minHeight: "44px", padding: "10px", backgroundColor: "var(--dg-primary)", color: "white", border: "none", borderRadius: "6px", cursor: "pointer", fontWeight: "bold", fontSize: "0.9em" },
  pwToggleBtn: { padding: "8px 14px", backgroundColor: "white", color: "var(--dg-sub)", border: "1.5px solid var(--dg-line)", borderRadius: "20px", cursor: "pointer", fontSize: "0.85em", fontWeight: "bold", display: "inline-flex", alignItems: "center", gap: "4px" }
};

export default MyPage;
