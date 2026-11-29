// src/admin/DashboardTab.js
import { useState, useEffect } from 'react';
import { adminUpdateGame, deleteGame, approveDibsByRenter, returnGamesByRenter, extendRentalsByRenter, fetchGameLogs, fetchAllLogs, fetchUsers, adminCancelDibs, markGameLost, returnRentalRequest, adminOwnerReclaim, adminOwnerReturn, adminRetireGame, adminRestoreGame } from '../api';
import GameFormModal from './GameFormModal';
import { saveGameEdit } from './saveGameEdit';
import UserSelectModal from './UserSelectModal'; // [NEW]
import ConfirmModal from '../components/ConfirmModal'; // [NEW]
import PromptModal from '../components/PromptModal';
import FilterBar from '../components/FilterBar';
import { TEXTS, getStatusColor } from '../constants';
import { useToast } from '../contexts/ToastContext';
import { useGameFilter } from '../hooks/useGameFilter';
import RentalInstanceList from './components/RentalInstanceList'; // [QUALITY] Component Extracted
import { RenterWorkListModal } from './components/RenterWorkList';
import { rentalDueDays } from '../lib/rentalDue';

// workListOpen/onCloseWorkList: 「오늘의 할 일」에서 여는 대여자별 처리 모달 (열림 상태는 Admin 이 가진다)
function DashboardTab({ games, loading, onReload, users, workListOpen = false, onCloseWorkList }) {
  const { showToast } = useToast();

  const [isEditModalOpen, setIsEditModalOpen] = useState(false);
  const [targetGame, setTargetGame] = useState(null);

  // 로그 관련 상태
  const [isLogModalOpen, setIsLogModalOpen] = useState(false);
  const [gameLogs, setGameLogs] = useState([]);
  const [logGameName, setLogGameName] = useState("");

  // [NEW] 로그 검색/필터 관련 상태
  const [logSearchInput, setLogSearchInput] = useState("");
  const [logSearchTerm, setLogSearchTerm] = useState("");
  const [logFilters, setLogFilters] = useState({
    RENT: true,
    RETURN: true,
    DIBS: false,
    CANCEL: false,
    OTHER: false
  });

  // [NEW] Confirm 모달 상태
  const [confirmModal, setConfirmModal] = useState({
    isOpen: false,
    title: "",
    message: "",
    onConfirm: null,
    type: "info"
  });

  // [새로운] 유저 선택 모달 상태
  const [userSelectModal, setUserSelectModal] = useState({
    isOpen: false,
    candidates: [],
    game: null,
    renterNameInput: "",
    actionType: "rent" // 'rent' or 'receive'
  });

  // [NEW] Confirm 모달 헬퍼 함수
  const showConfirmModal = (title, message, onConfirm, type = "info") => {
    setConfirmModal({ isOpen: true, title, message, onConfirm, type });
  };

  const closeConfirmModal = () => {
    setConfirmModal({ isOpen: false, title: "", message: "", onConfirm: null, type: "info" });
  };

  // 값 입력 모달 (window.prompt 대체)
  const [promptModal, setPromptModal] = useState({
    isOpen: false,
    title: "",
    message: "",
    defaultValue: "",
    placeholder: "",
    inputType: "text",
    onConfirm: null,
  });

  const showPromptModal = (opts) => {
    setPromptModal({ isOpen: true, ...opts });
  };

  const closePromptModal = () => {
    setPromptModal({
      isOpen: false, title: "", message: "", defaultValue: "",
      placeholder: "", inputType: "text", onConfirm: null,
    });
  };

  const [allUsers, setAllUsers] = useState([]);
  // 필터 관련 변수
  const [inputValue, setInputValue] = useState("");
  const [searchTerm, setSearchTerm] = useState("");
  const [renterFilter, setRenterFilter] = useState(""); // 대여자 이름 선택
  const [ownerFilter, setOwnerFilter] = useState(""); // [NEW] 소유자 필터
  const [selectedCategory, setSelectedCategory] = useState("전체");
  const [difficultyFilter, setDifficultyFilter] = useState("전체");
  const [playerFilter, setPlayerFilter] = useState("all");
  const [onlyAvailable, setOnlyAvailable] = useState(false);
  const [onlyOverdue, setOnlyOverdue] = useState(false); // [NEW] 연체만 보기
  const [openContactId, setOpenContactId] = useState(null); // 📞 팝오버가 열린 game.id
  // 상태 칩의 대여중·찜 구분. 대여가능·연체 칩은 기존 onlyAvailable·onlyOverdue 를 그대로 써서
  // PC 필터의 「대여 가능만」 체크박스와 칩이 같은 값을 본다
  const [statusFilter, setStatusFilter] = useState("all"); // 'all' | 'rented' | 'dibs' | 'owner'(소유자 보관) | 'retired'(떠난 게임)
  // 폰 폭에서 상태 칩·카테고리를 접어 두는 토글 (PC는 토글 없이 항상 노출 — Admin.css)
  const [filtersOpen, setFiltersOpen] = useState(false);


  // ⭐ 페이지 로드 시 유저 목록 가져오기
  useEffect(() => {
    if (Array.isArray(users)) {
      setAllUsers(users);
      return;
    }

    const loadUsers = async () => {
      try {
        const users = await fetchUsers(); // api.js에 추가한 함수 호출
        if (Array.isArray(users)) {
          setAllUsers(users);
        }
      } catch (e) {
        console.error("유저 목록 로드 실패:", e);
      }
    };
    loadUsers();
  }, [users]);

  // ⭐ [NEW] 이름 포함하는 모든 유저 찾기
  const findMatchingUsers = (nameStr) => {
    if (!nameStr) return [];
    if (!allUsers || allUsers.length === 0) return [];

    // 공백 제거 후 비교
    const cleanInput = nameStr.replace(/\s+/g, "");

    return allUsers.filter(u => {
      if (!u.name) return false;
      const cleanUserName = u.name.replace(/\s+/g, "");
      return cleanUserName.includes(cleanInput);
    });
  };

  // 검색어 디바운싱 (0.3초 딜레이)
  useEffect(() => {
    const timer = setTimeout(() => setSearchTerm(inputValue), 300);
    return () => clearTimeout(timer);
  }, [inputValue]);

  // --- 필터링 로직 (App.js에서 가져옴 + 대여자 필터 추가) ---
  // [개선] Custom Hook 사용
  const renterOptions = [...new Set(games.flatMap(game =>
    (game.rentals || []).map(rental =>
      (rental.renter_name || rental.profiles?.name || '').trim()
    ).filter(Boolean)
  ))].sort((a, b) => a.localeCompare(b, 'ko'));

  // 이름 선택은 정확히 일치하는 대여 기록으로 먼저 좁힌다.
  const renterGames = renterFilter ? games.filter(game =>
    (game.rentals || []).some(rental =>
      (rental.renter_name || rental.profiles?.name || '').trim() === renterFilter
    )
  ) : games;

  const baseFilteredGames = useGameFilter(renterGames, {
    searchTerm,
    ownerFilter, // [NEW] Admin 전용 - 소유자 필터
    selectedCategory,
    onlyAvailable,
    onlyOverdue, // [NEW]
    difficultyFilter,
    playerFilter,
    sortByName: false, // [FIX] Admin.js에서 정한 중요도 순서(찜>대여가능)를 유지하기 위해 이름 정렬 끔
    isAdmin: true // [NEW] Admin 모드 활성화 - TRPG 필터링 해제
  });

  const isGameRentedOut = (game) => game.adminStatus === '대여중' || game.adminStatus === '일부대여중';
  const hasDibs = (game) => game.adminStatus === '예약됨' || (game.rentals || []).some(r => r.type === 'DIBS' && !r.returned_at);
  // 소유자 보관(OWNER)·떠난 게임(retired_at) — 2026-11-29. 떠난 게임은 「떠난 게임」 칩에서만 보인다
  const isRetired = (game) => !!game.retired_at;
  const hasOwnerHold = (game) => (game.ownerHolds || []).length > 0;
  const filteredGames = statusFilter === "retired" ? baseFilteredGames.filter(isRetired)
    : (statusFilter === "rented" ? baseFilteredGames.filter(isGameRentedOut)
      : statusFilter === "dibs" ? baseFilteredGames.filter(hasDibs)
      : statusFilter === "owner" ? baseFilteredGames.filter(hasOwnerHold)
      : baseFilteredGames).filter(game => !isRetired(game));
  const ownerHoldCount = games.filter(hasOwnerHold).length;
  const retiredCount = games.filter(isRetired).length;

  // 연체 여부 계산 (목록의 dueDate는 가장 이른 반납 예정일)
  // 판정은 rentalDue.js 한 곳 — 마감 시각을 넘기는 순간 연체 1일 (KST 달력 기준, 오늘의 할 일 카드와 같다)
  const getOverdueDays = (game) => {
    if (!game.dueDate) return 0;
    const isRentedOut = game.adminStatus === '대여중' || game.adminStatus === '일부대여중';
    if (!isRentedOut) return 0;
    const due = rentalDueDays(game.dueDate);
    return due?.overdue ? Math.max(1, -due.days) : 0;
  };

  const overdueCount = games.reduce((acc, g) => acc + (getOverdueDays(g) > 0 ? 1 : 0), 0);

  // 상태 칩 — 한 번에 하나. 현재 칩은 상태 값에서 계산한다 (PC 체크박스로 바꿔도 칩이 따라온다)
  const activeStatus = onlyOverdue ? "overdue" : onlyAvailable ? "available" : statusFilter;
  const selectStatus = (key) => {
    setOnlyOverdue(key === "overdue");
    setOnlyAvailable(key === "available");
    setStatusFilter(["rented", "dibs", "owner", "retired"].includes(key) ? key : "all");
  };
  // 폰에서 숨기는 PC 상세 필터가 걸려 있으면(창을 줄인 경우 등) 안 보이는 채 목록을 거르지 않게 해제 칩을 띄운다
  const hiddenFilterActive = !!ownerFilter || difficultyFilter !== "전체" || playerFilter !== "all";
  const clearHiddenFilters = () => {
    setOwnerFilter(""); setDifficultyFilter("전체"); setPlayerFilter("all");
  };
  // 접힌 「필터」 토글에 보이는 적용 수 — 상태 칩(전체 외)·카테고리·숨긴 상세 필터
  const activeFilterCount = (activeStatus !== "all" ? 1 : 0) + (selectedCategory !== "전체" ? 1 : 0)
    + [renterFilter, ownerFilter, difficultyFilter !== "전체", playerFilter !== "all"].filter(Boolean).length;
  const statusChips = [
    { key: "all", label: "전체" },
    { key: "rented", label: "대여중" },
    { key: "dibs", label: "찜" },
    { key: "overdue", label: `연체 ${overdueCount}`, danger: overdueCount > 0 },
    { key: "available", label: "대여가능" },
    // 있을 때만 (또는 지금 고른 칩일 때) 띄운다
    ...(ownerHoldCount > 0 || statusFilter === "owner" ? [{ key: "owner", label: `소유자 보관 ${ownerHoldCount}` }] : []),
    ...(retiredCount > 0 || statusFilter === "retired" ? [{ key: "retired", label: `떠난 게임 ${retiredCount}` }] : []),
  ];

  // 필터 초기화 함수
  const resetFilters = () => {
    setInputValue(""); setSearchTerm(""); setRenterFilter(""); setOwnerFilter("");
    setSelectedCategory("전체"); setDifficultyFilter("전체");
    setPlayerFilter("all"); setOnlyAvailable(false); setOnlyOverdue(false); setStatusFilter("all");
  };

  // 여기까지 필터바 
  // ===================================


  // 카테고리 목록 추출
  const categories = ["전체", ...new Set(games.map(g => g.category).filter(Boolean))];

  // [NEW] 소유자 목록 추출 (null은 제외, 유니크만)
  const owners = [
    "전체",
    ...new Set(games.map(g => g.owner).filter(Boolean)), // null 제외
    "동아리방" // 동아리 소유 옵션
  ];


  // 수정 모달 열기
  const openEditModal = (game) => {
    setTargetGame(game); // 기존 게임 데이터를 그대로 넘김
    setIsEditModalOpen(true);
  };

  // 모달에서 '저장' 버튼 클릭 시
  const handleEditSubmit = async (formData) => {
    showConfirmModal(
      "게임 정보 수정",
      `[${formData.name}] 정보를 수정하시겠습니까?`,
      async () => {
        try {
          await saveGameEdit(targetGame.id, formData, showToast);
          showToast("수정되었습니다.", { type: "success" });
          setIsEditModalOpen(false);
          onReload();
        } catch (e) {
          console.error("Game edit error:", e);
          showToast("수정 실패: " + (e.message || String(e)), { type: "error" });
        }
      }
    );
  };

  // 현장 대여 핸들러 추가
  const handleDirectRent = (game) => {
    // 1. 대여자 이름 입력받기 (PromptModal)
    const promptMsg = TEXTS.ADMIN_RENT_PROMPT.replace("{gameName}", game.name);

    showPromptModal({
      title: "현장 대여 — 대여자 입력",
      message: promptMsg,
      defaultValue: "",
      placeholder: "이름을 입력하세요",
      inputType: "text",
      onConfirm: (renterName) => {
        if (!renterName || renterName.trim() === "") return;

        // 2. 일치하는 유저들 찾기
        const candidates = findMatchingUsers(renterName);

        // [CASE 1] 2명 이상 -> 선택 모달 띄우기
        if (candidates.length > 1) {
          setUserSelectModal({
            isOpen: true,
            candidates: candidates,
            game: game,
            renterNameInput: renterName
          });
          return;
        }

        // [CASE 2] 1명 -> 자동 선택 후 컨펌
        if (candidates.length === 1) {
          proceedRentWithUser(game, renterName, candidates[0]);
          return;
        }

        // [CASE 3] 0명 -> 수기 대여 컨펌
        proceedRentWithUser(game, renterName, null);
      },
    });
  };

  // 실제 대여 처리 (컨펌 포함)
  const proceedRentWithUser = (game, renterNameInput, matchedUser) => {
    let confirmMsg = TEXTS.ADMIN_RENT_CONFIRM_HeadsUp
      .replace("{gameName}", game.name)
      .replace("{renterName}", renterNameInput);

    if (matchedUser) {
      confirmMsg += TEXTS.ADMIN_RENT_CONFIRM_SUCCESS.replace("{userId}", matchedUser.id);
      confirmMsg += `\n(이름: ${matchedUser.name}, 학번: ${matchedUser.student_id || '-'}, 전화: ${matchedUser.phone || '-'})`;
    } else {
      confirmMsg += TEXTS.ADMIN_RENT_CONFIRM_FAIL;
      confirmMsg += "\n(비회원 수기 대여로 진행합니다)";
    }

    showConfirmModal(
      "현장 대여 확인",
      confirmMsg,
      async () => {
        try {
          await adminUpdateGame(game.id, "대여중", renterNameInput, matchedUser?.id);
          showToast(TEXTS.ADMIN_RENT_SUCCESS, { type: "success" });
          onReload();
        } catch (e) {
          console.error(e);
          showToast("처리 실패: " + (e.message || String(e)), { type: "error" });
        }
      },
      "warning"
    );
  };

  // [새로운] 실제 수령 처리 (컨펌 포함)
  const proceedReceiveWithUser = (game, renterNameInput, matchedUser) => {
    let confirmMsg = `[${game.name}] 현장 수령 확인하시겠습니까?\n\n대여자: ${renterNameInput}`;

    if (matchedUser) {
      confirmMsg += `\n✅ 회원 확인됨 (ID: ${matchedUser.id})`;
      confirmMsg += `\n(이름: ${matchedUser.name}, 학번: ${matchedUser.student_id || '-'}, 전화: ${matchedUser.phone || '-'})`;
    } else {
      confirmMsg += `\n⚠️ 회원 정보 없음 (비회원 수기 수령)`;
    }

    showConfirmModal(
      "수령 확인",
      confirmMsg,
      async () => {
        try {
          const res = await approveDibsByRenter(renterNameInput, matchedUser?.id);

          if (res.count > 0) {
            showToast(`${res.message}`, { type: "success" });

            if (res.failed > 0 && res.failedGames && res.failedGames.length > 0) {
              const failedList = res.failedGames.map(f => `${f.gameName} (${f.error})`).join(', ');
              showToast(`⚠️ 실패 목록: ${failedList}`, { type: "warning", duration: 8000 });
            }

            localStorage.removeItem('games_cache');
            await onReload();
          } else if (res.total === 0) {
            showToast("⚠️ 처리할 찜이 없습니다. (이미 수령되었거나 만료됨)", { type: "warning" });
            onReload();
          } else {
            showToast(`❌ 처리 실패: ${res.failedGames?.[0]?.error || '알 수 없는 오류'}`, { type: "error" });
            onReload();
          }
        } catch (e) {
          console.error('[DashboardTab] 수령 처리 실패:', e);
          showToast(`❌ 수령 처리 실패: ${e.message || String(e)}`, { type: "error" });
        }
      },
      "info"
    );
  };



  const handleCancelDibs = async (game, rentalId) => {
    const activeDibs = (game.rentals || []).filter(r =>
      r.type === 'DIBS' &&
      !r.returned_at &&
      (!rentalId || r.rental_id === rentalId)
    );

    if (activeDibs.length === 0) {
      showToast("취소할 찜 기록이 없습니다.", { type: "warning" });
      return;
    }

    const targetDibs = (rentalId || activeDibs.length === 1) ? activeDibs[0] : null;
    if (!targetDibs) {
      showToast("찜이 여러 건입니다. 개별 목록에서 취소할 예약을 선택해주세요.", { type: "warning" });
      return;
    }

    const renterName = targetDibs.renter_name || targetDibs.profiles?.name || "알 수 없음";

    showConfirmModal(
      "찜 취소 확인",
      `[${game.name}] ${renterName}님의 찜을 취소하시겠습니까?`,
      async () => {
        try {
          await adminCancelDibs(game.id, targetDibs.rental_id);
          showToast("찜이 취소되었습니다.", { type: "success" });
          localStorage.removeItem('games_cache');
          onReload();
        } catch (e) {
          console.error('[DashboardTab] 찜 취소 실패:', e);
          showToast(`❌ 찜 취소 실패: ${e.message || String(e)}`, { type: "error" });
        }
      },
      "warning"
    );
  };

  const handleMarkLost = async (game, rentalId) => {
    const activeRentals = (game.rentals || []).filter(r =>
      r.type === 'RENT' &&
      !r.returned_at &&
      (!rentalId || r.rental_id === rentalId)
    );

    if (activeRentals.length === 0 && game.active_rental_count !== 1) {
      showToast("분실 처리할 대여 기록이 없습니다.", { type: "warning" });
      return;
    }

    const targetRental = (rentalId || activeRentals.length === 1) ? activeRentals[0] : null;
    if (!targetRental && activeRentals.length > 1) {
      showToast("대여 건이 여러 건입니다. 개별 목록에서 분실 처리할 대여 건을 선택해주세요.", { type: "warning" });
      return;
    }

    const renterName = targetRental?.renter_name || targetRental?.profiles?.name || game.renter?.split(',')[0]?.trim() || "알 수 없음";

    showConfirmModal(
      "분실 처리 확인",
      `[${game.name}] ${renterName}님의 대여 건을 분실 처리하시겠습니까?\n\n대여 기록이 종료되고 재고가 1개 차감됩니다.`,
      async () => {
        try {
          const res = await markGameLost(game.id, targetRental?.rental_id || null);
          showToast(res?.message || "분실 처리되었습니다.", { type: "success" });
          localStorage.removeItem('games_cache');
          onReload();
        } catch (e) {
          console.error('[DashboardTab] 분실 처리 실패:', e);
          showToast(`❌ 분실 처리 실패: ${e.message || String(e)}`, { type: "error" });
        }
      },
      "danger"
    );
  };

  // 4. 스마트 반납 (일괄 처리 로직)
  const handleReturn = async (game, rentalId) => {
    // [MOD] 특정 rentalId가 '명시적'으로 전달된 경우 (드롭다운 개별 버튼 클릭) 즉시 처리
    if (rentalId) {
      const targetRental = game.rentals?.find(r => r.rental_id === rentalId);
      const renterName = targetRental?.renter_name || targetRental?.profiles?.name || "알 수 없음";
      const userId = targetRental?.user_id || null;

      showConfirmModal(
        "반납 확인",
        `[${game.name}] ${renterName}님의 대여 건을 반납 처리하시겠습니까?`,
        async () => {
          try {
            const res = await returnGamesByRenter(null, userId, null, rentalId);
            if (res.count > 0) {
              showToast("반납되었습니다.", { type: "success" });
              onReload();
            } else {
              showToast(`❌ 반납 처리 실패: 매칭되는 대여 기록이 없습니다.`, { type: "error" });
            }
          } catch (e) {
            console.error('[DashboardTab] 반납 처리 실패:', e);
            showToast(`❌ 반납 처리 실패: ${e.message || String(e)}`, { type: "error" });
          }
        }
      );
      return;
    }

    // [MOD] 메인 카드 버튼 클릭 시
    // [FIX] renter_name이 '회원'(웹 대여) 또는 null(키오스크)일 수 있으므로 userId 기반 매칭 우선
    const userId = game.renterId || null;
    const renterName = game.renter;
    const firstRenter = renterName?.split(',')[0].trim();
    if (!firstRenter && !userId) return;

    // [FIX] userId 있으면 userId로, 없으면 이름으로 카운팅 (renter_name='회원' 오매칭 방지)
    const totalUserRentals = games.reduce((acc, g) => {
      const userRentals = g.rentals?.filter(r =>
        r.type === 'RENT' &&
        !r.returned_at &&
        (userId
          ? r.user_id === userId
          : (r.renter_name === firstRenter || r.profiles?.name === firstRenter))
      ) || [];
      return acc + userRentals.length;
    }, 0);

    // 단일 건인 경우 -> 바로 반납 컨펌
    if (totalUserRentals <= 1) {
      // [FIX] RENT 타입 중에서 명시적으로 찾아 finalRentalId 설정
      const targetRental = game.rentals?.find(r => r.type === 'RENT' && !r.returned_at)
        || game.rentals?.[0];
      const finalRentalId = targetRental?.rental_id;
      const displayName = firstRenter || "알 수 없음";

      showConfirmModal(
        "반납 확인",
        `[${game.name}] ${displayName}님의 대여 건을 반납 처리하시겠습니까?`,
        async () => {
          try {
            const res = await returnGamesByRenter(null, userId, null, finalRentalId);
            if (res.count > 0) {
              showToast("반납되었습니다.", { type: "success" });
              onReload();
            } else {
              showToast(`❌ 반납 실패`, { type: "error" });
            }
          } catch (e) {
            console.error('[DashboardTab] 반납 처리 실패:', e);
            showToast(`❌ 반납 처리 실패: ${e.message || String(e)}`, { type: "error" });
          }
        }
      );
    } else {
      // 여러 개 빌린 경우 -> 일괄 반납 유도
      showConfirmModal(
        "일괄 반납 확인",
        `💡 [${firstRenter}] 님이 빌려간 게임이 총 ${totalUserRentals}개입니다.\n(다른 게임 포함)\n\n모두 한꺼번에 '반납' 처리하시겠습니까?`,
        async () => {
          try {
            const res = await returnGamesByRenter(firstRenter, userId);
            if (res.count > 0) {
              showToast(`${res.count}건이 일괄 반납되었습니다.`, { type: "success" });
            } else {
              showToast("❌ 반납 처리 실패: 대여 기록을 찾을 수 없습니다.", { type: "error" });
            }
            onReload();
          } catch (e) {
            console.error('[DashboardTab] 일괄 반납 실패:', e);
            showToast(`❌ 일괄 반납 실패: ${e.message || String(e)}`, { type: "error" });
          }
        },
        "warning"
      );
    }
  };

  // 4-1. [NEW] 기한 연장 로직 (자정 자동 마감)
  const handleExtend = (game, rentalId) => {
    // 1. 단일(개별) 연장
    if (rentalId) {
      const targetRental = game.rentals?.find(r => r.rental_id === rentalId);
      const renterName = targetRental?.renter_name || targetRental?.profiles?.name || "알 수 없음";
      const userId = targetRental?.user_id || null;

      showPromptModal({
        title: "기한 연장",
        message: `[${renterName}] 님의 [${game.name}] 기한을 며칠 연장하시겠습니까?\n(입력한 일수의 자정 24시에 마감됩니다)\n\n기본값: 7일`,
        defaultValue: "7",
        inputType: "number",
        min: 1,
        onConfirm: async (daysStr) => {
          const days = parseInt(daysStr) || 7;
          try {
            const res = await extendRentalsByRenter(null, userId, null, rentalId, days);
            if (res.count > 0) {
              showToast(`${days}일 연장 처리 완료! (${res.count}건)`, { type: "success" });
              onReload();
            } else {
              showToast(`❌ 연장 처리 실패: ${res.message || '매칭되는 대여 기록 없음'}`, { type: "error" });
            }
          } catch (e) {
            console.error('[DashboardTab] 연장 처리 실패:', e);
            showToast(`❌ 연장 처리 실패: ${e.message || String(e)}`, { type: "error" });
          }
        },
      });
      return;
    }

    // 2. 다중 대여 일괄 연장
    const userId = game.renterId || null;
    const renterName = game.renter;
    const firstRenter = renterName?.split(',')[0].trim();
    if (!firstRenter && !userId) return;

    const totalUserRentals = games.reduce((acc, g) => {
      const userRentals = g.rentals?.filter(r =>
        r.type === 'RENT' && !r.returned_at &&
        (userId ? r.user_id === userId : (r.renter_name === firstRenter || r.profiles?.name === firstRenter))
      ) || [];
      return acc + userRentals.length;
    }, 0);

    const displayName = firstRenter || "알 수 없음";

    if (totalUserRentals <= 1) {
      const targetRental = game.rentals?.find(r => r.type === 'RENT' && !r.returned_at) || game.rentals?.[0];
      const finalRentalId = targetRental?.rental_id;

      showPromptModal({
        title: "기한 연장",
        message: `[${displayName}] 님의 [${game.name}] 기한을 며칠 연장하시겠습니까?\n\n기본값: 7일`,
        defaultValue: "7",
        inputType: "number",
        min: 1,
        onConfirm: async (daysStr) => {
          const days = parseInt(daysStr) || 7;
          try {
            const res = await extendRentalsByRenter(null, userId, null, finalRentalId, days);
            if (res.count > 0) {
              showToast(`${days}일 연장 완료!`, { type: "success" });
              onReload();
            } else {
              showToast(`❌ 연장 실패: ${res.message}`, { type: "error" });
            }
          } catch (e) {
            console.error('[DashboardTab] 연장 실패:', e);
            showToast(`❌ 연장 실패: ${e.message || String(e)}`, { type: "error" });
          }
        },
      });
    } else {
      showPromptModal({
        title: "일괄 연장",
        message: `💡 [${displayName}] 님이 빌려간 게임이 총 ${totalUserRentals}개입니다.\n모든 기록의 기한을 일괄 연장하시겠습니까?\n\n며칠 연장할까요? (기본 7일)`,
        defaultValue: "7",
        inputType: "number",
        min: 1,
        onConfirm: async (daysStr) => {
          const days = parseInt(daysStr) || 7;
          try {
            const res = await extendRentalsByRenter(firstRenter, userId, null, null, days);
            if (res.count > 0) {
              showToast(`총 ${res.count}건이 ${days}일 일괄 연장되었습니다!`, { type: "success" });
              onReload();
            } else {
              showToast(`❌ 일괄 연장 실패: ${res.message}`, { type: "error" });
            }
          } catch (e) {
            console.error('[DashboardTab] 일괄 연장 실패:', e);
            showToast(`❌ 일괄 연장 실패: ${e.message || String(e)}`, { type: "error" });
          }
        },
      });
    }
  };

  // 5. [개선] 스마트 수령 (일괄 찜 처리 로직 + 동명이인 처리)
  const handleReceive = async (game, rentalId) => {
    // [MOD] 특정 rentalId가 '명시적'으로 전달된 경우 (드롭다운 개별 버튼 클릭) 즉시 처리
    if (rentalId) {
      const targetRental = game.rentals?.find(r => r.rental_id === rentalId);
      const renterName = targetRental?.renter_name || targetRental?.profiles?.name || "관리자";
      const userId = targetRental?.user_id;

      showConfirmModal(
        "수령 확인",
        `[${game.name}] ${renterName}님의 수령을 확인하시겠습니까?`,
        async () => {
          try {
            await adminUpdateGame(game.id, "대여중", renterName, userId, rentalId);
            showToast("수령 처리되었습니다.", { type: "success" });
            localStorage.removeItem('games_cache');
            onReload();
          } catch (e) {
            console.error('[DashboardTab] 수령 처리 실패:', e);
            showToast(`❌ 수령 처리 실패: ${e.message || '매칭되는 찜 기록이 없거나 DB 오류'}`, { type: "error" });
          }
        }
      );
      return;
    }

    // [2] Bulk 로직
    const renterNameInput = game.renter?.split(',')[0].trim();
    if (!renterNameInput) return;

    // [FIX] 모든 게임을 뒤져서 이 사람이 예약한 '전체' 건수 합산
    const totalUserDibs = games.reduce((acc, g) => {
      const userDibs = g.rentals?.filter(r =>
        r.type === 'DIBS' &&
        !r.returned_at &&
        (r.renter_name === renterNameInput || r.profiles?.name === renterNameInput)
      ) || [];
      return acc + userDibs.length;
    }, 0);

    // [개선] 동명이인 처리
    let userId = game.renterId;
    if (!userId) {
      const candidates = findMatchingUsers(renterNameInput);
      if (candidates.length > 1) {
        setUserSelectModal({
          isOpen: true,
          candidates: candidates,
          game: game,
          renterNameInput: renterNameInput,
          actionType: 'receive'
        });
        return;
      }
      if (candidates.length === 1) userId = candidates[0].id;
    }

    // 단일 수령 처리
    if (totalUserDibs <= 1) {
      // [FIX] rentals[0]은 RENT일 수 있음 — 반드시 활성 DIBS를 찾아 지정 (오타겟 시 신규 대여가 생성됨)
      const finalRentalId = game.rentals?.find(r => r.type === 'DIBS' && !r.returned_at)?.rental_id;
      showConfirmModal(
        "수령 확인",
        `[${game.name}] 현장 수령 확인하시겠습니까?`,
        async () => {
          try {
            await adminUpdateGame(game.id, "대여중", renterNameInput, userId, finalRentalId);
            showToast("수령 완료", { type: "success" });
            localStorage.removeItem('games_cache');
            onReload();
          } catch (e) {
            console.error('[DashboardTab] 수령 실패:', e);
            showToast(`❌ 수령 실패: ${e.message || String(e)}`, { type: "error" });
          }
        },
        "info"
      );
    } else {
      // 일괄 수령 처리
      showConfirmModal(
        "일괄 수령 확인",
        `💡 [${renterNameInput}] 님이 예약한 게임이 총 ${totalUserDibs}개입니다.\n\n모두 한꺼번에 '대여중'으로 처리하시겠습니까?`,
        async () => {
          try {
            const res = await approveDibsByRenter(renterNameInput, userId);
            if (res.count > 0) {
              showToast(`${res.count}건 일괄 수령 완료!`, { type: "success" });
              localStorage.removeItem('games_cache');
              onReload();
            } else {
              showToast(`❌ 처리 실패`, { type: "error" });
            }
          } catch (e) {
            console.error('[DashboardTab] 일괄 수령 실패:', e);
            showToast(`❌ 일괄 수령 실패: ${e.message || String(e)}`, { type: "error" });
          }
        },
        "info"
      );
    }
  };

  // 단체(외부) 대여 반납 — 신청 단위로 한 번에 (부분 반납 없음). HOLD 행의 request_id(관리자에게만 옴)로 부른다
  const handleReturnHold = (game, rental) => {
    if (!rental?.request_id) {
      showToast("신청 정보가 없어 반납할 수 없습니다. 외부 대여 신청 탭에서 처리해 주세요.", { type: "warning" });
      return;
    }
    const sameRequest = games.flatMap(g => (g.rentals || [])
      .filter(r => r.type === 'HOLD' && !r.returned_at && r.request_id === rental.request_id)
      .map(() => g.name));
    showConfirmModal(
      "단체 대여 반납",
      `[${rental.renter_name || '단체'}] 신청의 게임 ${sameRequest.length}개를 한 번에 반납 처리합니다.\n${sameRequest.join(', ')}`,
      async () => {
        try {
          const { data, error } = await returnRentalRequest(rental.request_id);
          if (error) throw error;
          if (data && data.success === false) {
            showToast(data.message || "반납 실패", { type: "error" });
            return;
          }
          showToast(data?.overdue_days > 0 ? `반납 완료 — 단체 연체 ${data.overdue_days}일` : "반납 완료", { type: "success" });
          onReload();
        } catch (e) {
          console.error('[DashboardTab] 단체 반납 실패:', e);
          showToast(`반납 실패: ${e.message || String(e)}`, { type: "error" });
        }
      },
      "info"
    );
  };

  // ===== 소유자 보관·떠난 게임 (2026-11-29) =====
  // 소유자 회수: 지정한 대여 건 → (지정 없음) 남은 재고가 있으면 재고 1개, 없고 대여가 1건이면 그 건
  const handleOwnerReclaim = (game, rentalId) => {
    const owner = game.owner?.trim();
    if (!owner) return;
    const openRents = (game.rentals || []).filter(r => r.type === 'RENT' && !r.returned_at);
    let target = null;
    if (rentalId) {
      target = openRents.find(r => r.rental_id === rentalId) || null;
      if (!target) {
        showToast("바꿀 대여 기록을 찾을 수 없습니다.", { type: "warning" });
        return;
      }
    } else if (game.available_count <= 0) {
      if (openRents.length === 1) target = openRents[0];
      else if (openRents.length > 1) {
        showToast("대여 건이 여러 개입니다. 개별 목록에서 소유자가 가져간 건을 골라 주세요.", { type: "warning" });
        return;
      } else {
        showToast("빌려 간 건도 남은 재고도 없습니다.", { type: "warning" });
        return;
      }
    }
    const who = target ? (target.renter_name || target.profiles?.name || "알 수 없음") : null;
    const message = target
      ? `[${game.name}] ${who}님의 대여 건을 소유자(${owner}) 보관으로 바꿉니다.\n\n연체·대여 통계에서 빠지고, 부원 화면에는 「소유자 보관 중」으로 보입니다.\n돌아오면 「돌아옴」을 눌러 주세요.`
      : `[${game.name}] 남은 재고 1개를 소유자(${owner}) 보관으로 잡습니다.\n\n돌아오기 전까지 빌릴 수 없습니다. 돌아오면 「돌아옴」을 눌러 주세요.`;
    showConfirmModal("소유자 회수", message, async () => {
      try {
        const res = await adminOwnerReclaim(game.id, target?.rental_id);
        showToast(res.message || "소유자 보관으로 돌렸습니다.", { type: "success" });
        onReload();
      } catch (e) {
        console.error('[DashboardTab] 소유자 회수 실패:', e);
        showToast(`소유자 회수 실패: ${e.message || String(e)}`, { type: "error" });
      }
    }, "warning");
  };

  const handleOwnerReturn = (game, hold) => {
    showConfirmModal(
      "소유자 보관 — 돌아옴",
      `[${game.name}] 소유자(${hold.renter_name || game.owner || "알 수 없음"})에게서 돌아왔습니까?\n\n다시 빌릴 수 있는 상태가 됩니다.`,
      async () => {
        try {
          const res = await adminOwnerReturn(game.id, hold.rental_id);
          showToast(res.message || "돌아옴 처리했습니다.", { type: "success" });
          onReload();
        } catch (e) {
          console.error('[DashboardTab] 돌아옴 처리 실패:', e);
          showToast(`돌아옴 처리 실패: ${e.message || String(e)}`, { type: "error" });
        }
      },
      "info"
    );
  };

  // 떠난 게임: 소유자 보관 건을 닫으며 재고 1개를 영영 뺀다. 마지막 1개면 부원 목록에서 빠진다 (기록·리뷰는 남는다)
  const handleRetire = (game, hold) => {
    const last = (game.quantity ?? 1) <= 1;
    showPromptModal({
      title: "떠난 게임으로",
      message: `[${game.name}] 소유자 보관 건을 닫고 재고 1개를 영영 뺍니다.`
        + (last
          ? `\n마지막 1개라 부원 목록에서 빠집니다. 리뷰·기록은 남고, 같은 게임을 다시 들이면 게임 추가에서 되살릴 수 있습니다.`
          : `\n남는 재고: ${(game.quantity ?? 1) - 1}개`)
        + `\n\n메모 (선택, 예: 졸업)`,
      defaultValue: "",
      placeholder: "메모 (선택)",
      inputType: "text",
      onConfirm: async (note) => {
        try {
          const res = await adminRetireGame(game.id, hold?.rental_id, note?.trim());
          showToast(res.message || "처리했습니다.", { type: "success" });
          onReload();
        } catch (e) {
          console.error('[DashboardTab] 떠난 게임 처리 실패:', e);
          showToast(`떠난 게임 처리 실패: ${e.message || String(e)}`, { type: "error" });
        }
      },
    });
  };

  const handleRestore = (game) => {
    showPromptModal({
      title: "떠난 게임 되살리기",
      message: `[${game.name}] 을(를) 재고 1개로 다시 들입니다. 리뷰·기록이 그대로 이어집니다.\n(더 있으면 되살린 뒤 재고 추가)\n\n소유자 — 비우면 동아리 소유`,
      defaultValue: game.owner || "",
      placeholder: "소유자 이름 (비우면 동아리)",
      inputType: "text",
      onConfirm: async (owner) => {
        try {
          const res = await adminRestoreGame(game.id, owner?.trim(), 1);
          showToast(res.message || "되살렸습니다.", { type: "success" });
          onReload();
        } catch (e) {
          console.error('[DashboardTab] 되살리기 실패:', e);
          showToast(`되살리기 실패: ${e.message || String(e)}`, { type: "error" });
        }
      },
    });
  };

  const handleDelete = async (game) => {
    showConfirmModal(
      "게임 삭제",
      `[${game.name}] 정말 삭제합니까?\n되돌릴 수 없습니다.`,
      async () => {
        try {
          await deleteGame(game.id);
          showToast("삭제되었습니다.", { type: "success" });
          onReload();
        } catch (e) {
          console.error('[DashboardTab] 게임 삭제 실패:', e);
          showToast(`삭제 실패: ${e.message || '알 수 없는 오류'}`, { type: "error" });
        }
      },
      "danger"
    );
  };

  // ⭐ [추가] 개별 로그 보기 핸들러
  const handleShowLogs = async (game) => {
    setLogGameName(game.name);
    setGameLogs([]); // 초기화

    // [NEW] 필터 및 검색어 초기화
    setLogSearchInput("");
    setLogSearchTerm("");
    setLogFilters({
      RENT: true,
      RETURN: true,
      DIBS: true,
      CANCEL: true,
      OTHER: true
    });

    setIsLogModalOpen(true);

    try {
      const logs = await fetchGameLogs(game.id);
      setGameLogs(logs);
    } catch (e) {
      console.error('[DashboardTab] 개별 게임 로그 로딩 실패:', e);
      showToast("로그를 불러오지 못했습니다.", { type: "error" });
    }
  };

  // ⭐ [NEW] 전체 로그 보기 핸들러
  const handleShowAllLogs = async () => {
    setLogGameName("전체"); // 전체 모드
    setGameLogs([]); // 초기화

    // 필터 및 검색어 초기화 (기본: 대여/반납만)
    setLogSearchInput("");
    setLogSearchTerm("");
    setLogFilters({
      RENT: true,
      RETURN: true,
      DIBS: false,
      CANCEL: false,
      OTHER: false
    });

    setIsLogModalOpen(true);

    try {
      const logs = await fetchAllLogs();
      setGameLogs(logs);
    } catch (e) {
      console.error('[DashboardTab] 전체 로그 로딩 실패:', e);
      showToast("전체 로그를 불러오지 못했습니다.", { type: "error" });
    }
  };

  // [NEW] 디바운스 - 로그용
  useEffect(() => {
    const timer = setTimeout(() => setLogSearchTerm(logSearchInput), 300);
    return () => clearTimeout(timer);
  }, [logSearchInput]);

  // 외부 탭 시 연락 팝오버 닫기.
  // click 대신 pointerdown: iOS Safari는 클릭 핸들러 없는 요소를 탭해도 click을 document까지 올리지 않는다.
  useEffect(() => {
    if (openContactId === null) return;
    const handler = (e) => {
      if (e.target.closest?.('[data-contact-popover]')) return;
      setOpenContactId(null);
    };
    document.addEventListener('pointerdown', handler);
    return () => document.removeEventListener('pointerdown', handler);
  }, [openContactId]);

  // 좁은 화면에서는 팝오버를 앵커 대신 화면 하단 시트로 띄운다 (오른쪽 밖으로 잘리는 문제)
  const isNarrowScreen = typeof window !== 'undefined' && window.innerWidth < 600;

  return (
    <div>
      {/* 대여자별 처리 모달 — 열려 있는 동안 재조회(loading)가 있어도 언마운트하지 않아 검색어·펼침이 유지된다 */}
      <RenterWorkListModal
        isOpen={workListOpen}
        onClose={onCloseWorkList}
        initialView="overdue"
        games={games}
        users={allUsers}
        onReceive={handleReceive}
        onCancelDibs={handleCancelDibs}
        onReturn={handleReturn}
        onExtend={handleExtend}
        onMarkLost={handleMarkLost}
        onReturnHold={handleReturnHold}
      />

      {/* 게임 관리 제목 줄 — 오른쪽 작은 「이력」 (전체 이력 조회) */}
      <div className="admin-games-head">
        <h3 style={{ margin: 0 }}>게임 관리 ({games.length})</h3>
        <button type="button" className="admin-text-btn" onClick={handleShowAllLogs}>이력</button>
      </div>

      {/* 검색 + (폰) 필터 토글 + 새로고침 — 폰 접힘 상태는 이 한 줄뿐.
          FilterBar 는 사용자 검색 화면과 공용이라 검색만 여기로 빼고(hideSearch) 컴포넌트는 그대로 둔다 */}
      <div className="admin-games-search">
        <input
          type="text"
          className="admin-input"
          placeholder="🔍 검색 (태그는 #)"
          aria-label="게임 이름 또는 태그 검색"
          value={inputValue}
          onChange={(e) => setInputValue(e.target.value)}
        />
        <button
          type="button"
          className={`admin-filter-toggle ${activeFilterCount > 0 ? "has-active" : ""}`}
          aria-expanded={filtersOpen}
          aria-controls="admin-games-filters"
          aria-label={`필터 ${filtersOpen ? "접기" : "펼치기"}${activeFilterCount > 0 ? ` (적용 ${activeFilterCount}개)` : ""}`}
          onClick={() => setFiltersOpen(prev => !prev)}
        >
          필터{activeFilterCount > 0 ? ` ${activeFilterCount}` : ""} {filtersOpen ? "▲" : "▼"}
        </button>
        <button type="button" className="admin-icon-btn" onClick={onReload} aria-label="새로고침" title="새로고침">↻</button>
      </div>

      {/* 상태 칩 (+ 폰에서는 카테고리) — 한 줄, 넘치면 가로 스크롤. 폰에서는 「필터」로 펼쳤을 때만 */}
      <div id="admin-games-filters" className={`admin-status-chips ${filtersOpen ? "is-open" : ""}`} role="group" aria-label="상태 필터">
        {statusChips.map(c => (
          <button
            key={c.key}
            type="button"
            className={`admin-chip ${activeStatus === c.key ? "active" : ""} ${c.danger ? "is-danger" : ""}`}
            aria-pressed={activeStatus === c.key}
            onClick={() => selectStatus(c.key)}
          >
            {c.label}
          </button>
        ))}
        <select
          className="admin-select admin-only-mobile"
          value={selectedCategory}
          onChange={(e) => setSelectedCategory(e.target.value)}
          aria-label="카테고리 선택"
        >
          {categories.map(cat => <option key={cat} value={cat}>{cat}</option>)}
        </select>
        <select
          className="admin-select admin-only-mobile"
          value={renterFilter}
          onChange={(e) => setRenterFilter(e.target.value)}
          aria-label="대여·예약자 선택"
        >
          <option value="">대여·예약자 전체</option>
          {renterFilter && !renterOptions.includes(renterFilter) && (
            <option value={renterFilter}>{renterFilter} (현재 내역 없음)</option>
          )}
          {renterOptions.map(name => <option key={name} value={name}>{name}</option>)}
        </select>
        {hiddenFilterActive && (
          <button type="button" className="admin-chip is-danger admin-only-mobile" onClick={clearHiddenFilters}>
            상세 필터 해제
          </button>
        )}
      </div>

      {/* PC 상세 필터 — 폰에서는 숨긴다 (대여가능은 칩, 대여자는 「대여자별 처리」 모달이 대신한다) */}
      <div className="admin-desktop-filters">
      <FilterBar
        inputValue={inputValue} setInputValue={setInputValue}
        hideSearch
        selectedCategory={selectedCategory} setSelectedCategory={setSelectedCategory}
        difficultyFilter={difficultyFilter} setDifficultyFilter={setDifficultyFilter}
        playerFilter={playerFilter} setPlayerFilter={setPlayerFilter}
        onlyAvailable={onlyAvailable} setOnlyAvailable={(v) => { setOnlyAvailable(v); if (v) { setOnlyOverdue(false); setStatusFilter("all"); } }}
        categories={categories}
        onReset={resetFilters}
        isAdmin={true}                   // 관리자 모드 켜기
        renterFilter={renterFilter}      // 대여자 검색 state
        renterOptions={renterOptions}
        setRenterFilter={setRenterFilter}
        ownerFilter={ownerFilter}        // [NEW] 소유자 검색 state
        setOwnerFilter={setOwnerFilter}
      />
      </div>

      {loading ? (
        <div style={{ textAlign: "center", padding: "40px", color: "var(--admin-text-sub)" }}>데이터를 불러오는 중... ⏳</div>
      ) : (
        <div style={{ display: "grid", gap: "10px" }}>
          {filteredGames.map(game => {
            const overdueDays = getOverdueDays(game);
            const isOverdue = overdueDays > 0;
            return (
            <div
              key={game.id}
              className="admin-card"
              style={{
                display: "flex",
                justifyContent: "space-between",
                alignItems: "center",
                flexWrap: "wrap",
                gap: "10px",
                ...(isOverdue ? { border: "2px solid #e74c3c", boxShadow: "0 0 0 2px rgba(231, 76, 60, 0.15)" } : {}),
              }}
            >
              <div style={{ flex: 1, minWidth: "200px" }}>
                <div style={{ fontWeight: "bold", fontSize: "1.05em" }}>
                  {game.name}
                  {/* [MOD] 관리자 화면에서는 adminStatus(예약>대여)를 배지로 표시 */}
                  <span style={{ ...styles.statusBadge, background: getStatusColor(game.adminStatus) }}>
                    {game.adminStatus}
                  </span>

                  {/* 연체 뱃지 */}
                  {isOverdue && (
                    <span
                      style={{
                        marginLeft: "8px",
                        fontSize: "0.8em",
                        padding: "2px 8px",
                        borderRadius: "12px",
                        background: "#e74c3c",
                        color: "white",
                        fontWeight: "bold",
                      }}
                      title={`반납 예정일: ${new Date(game.dueDate).toLocaleDateString('ko-KR')}`}
                    >
                      ⚠️ {overdueDays}일 연체
                    </span>
                  )}

                  {/* [RESTORED] 대여자 이름 표시 (단일 대여 시 가시성 확보) */}
                  {game.renter && (
                    <span style={{ marginLeft: "10px", color: "var(--admin-primary)", fontSize: "0.9em" }}>
                      👤 {game.renter}
                    </span>
                  )}

                  {/* 대여자 연락처 팝오버 — 연체된 사용자에게 빠르게 연락 */}
                  {game.renter && (game.rentals?.length > 0) && (
                    <span style={{ position: "relative", display: "inline-block", marginLeft: "6px" }} data-contact-popover>
                      <button
                        onClick={(e) => {
                          e.stopPropagation();
                          setOpenContactId(prev => prev === game.id ? null : game.id);
                        }}
                        title="대여자 연락처 보기"
                        aria-label="대여자 연락처 보기"
                        aria-expanded={openContactId === game.id}
                        style={{
                          background: "none",
                          border: "none",
                          cursor: "pointer",
                          fontSize: "1em",
                          padding: "8px 10px",
                          color: "var(--admin-primary)",
                          borderRadius: "4px",
                        }}
                      >📞</button>
                      {openContactId === game.id && (
                        <div
                          style={isNarrowScreen ? styles.contactSheet : styles.contactPopover}
                          onClick={(e) => e.stopPropagation()}
                          role="dialog"
                        >
                          <div style={{ fontSize: "0.75em", color: "var(--admin-text-sub)", marginBottom: "6px" }}>
                            대여자 연락처
                          </div>
                          {(game.rentals || []).map((r) => {
                            const user = r.user_id ? allUsers.find(u => u.id === r.user_id) : null;
                            const displayName = user?.name || r.renter_name || r.profiles?.name || '알 수 없음';
                            const phone = user?.phone || r.profiles?.phone || null;
                            return (
                              <div key={r.rental_id} style={styles.contactRow}>
                                <strong style={{ color: "var(--admin-text-main)" }}>{displayName}</strong>
                                {phone ? (
                                  <a
                                    href={`tel:${phone}`}
                                    style={{ color: "#3498db", marginLeft: "8px", textDecoration: "none" }}
                                  >
                                    {phone}
                                  </a>
                                ) : (
                                  <span style={{ color: "var(--admin-text-sub)", marginLeft: "8px", fontSize: "0.9em" }}>
                                    (비회원/번호 없음)
                                  </span>
                                )}
                              </div>
                            );
                          })}
                          <button
                            onClick={() => setOpenContactId(null)}
                            style={{
                              marginTop: "8px",
                              padding: "8px 14px",
                              fontSize: "0.85em",
                              background: "transparent",
                              border: "1px solid var(--admin-border)",
                              color: "var(--admin-text-sub)",
                              borderRadius: "4px",
                              cursor: "pointer",
                            }}
                          >닫기</button>
                        </div>
                      )}
                    </span>
                  )}

                  {/* [NEW] 다중 카피 정보 표시 */}
                  {game.quantity >= 2 && (
                    <span style={{ marginLeft: "8px", fontSize: "0.85em", color: "var(--admin-text-sub)", fontWeight: "normal" }}>
                      ({game.rentals ? game.rentals.filter(r => r.type === 'RENT').length : 0}/{game.quantity} 대여중)
                    </span>
                  )}
                </div>
                <div style={{ fontSize: "0.85em", color: "var(--admin-text-sub)", marginTop: "5px", lineHeight: "1.4" }}>
                  <span style={{ color: "#e67e22", marginRight: "10px" }}>난이도: {game.difficulty || "-"}</span>
                  {game.playingtime && <span style={{ marginRight: "10px" }}>⏱️ {game.playingtime}</span>}
                  {game.owner && <span style={{ marginRight: "10px" }}>👤 소유자: {game.owner}</span>}
                  <span title="유튜브 설명 영상" style={{ cursor: "help", opacity: game.video_url ? 1 : 0.3, marginRight: "5px" }}>
                    {game.video_url ? "📺" : "📺❌"}
                  </span>
                  <span title="추천 멘트" style={{ cursor: "help", opacity: game.recommendation_text ? 1 : 0.3 }}>
                    {game.recommendation_text ? "📝" : "📝❌"}
                  </span>
                  <br />
                  태그: <span style={{ color: "var(--admin-primary)" }}>{game.tags || "(없음)"}</span>
                </div>

                {/* [NEW] 품질 개선: 개별 대여 인스턴스 리스트 (Component Extracted) */}
                {/* [MOD] 2인 이상 빌려간 경우에만 개별 블록 노출 / 1명일 때는 메인 버튼에서 처리 */}
                {game.rentals?.length > 1 && (
                  <RentalInstanceList
                    game={game}
                    onReturn={handleReturn}
                    onReceive={handleReceive}
                    onExtend={handleExtend}
                    onCancelDibs={handleCancelDibs}
                    onMarkLost={handleMarkLost}
                    onReturnHold={handleReturnHold}
                    onOwnerReclaim={handleOwnerReclaim}
                  />
                )}

                {/* 소유자 보관 건 — 기한·연체 없음. 돌아오면 「돌아옴」, 영영 안 오면 「떠난 게임으로」 */}
                {game.ownerHolds?.length > 0 && (
                  <div style={{ marginTop: "8px", display: "flex", flexDirection: "column", gap: "6px" }}>
                    {game.ownerHolds.map(h => (
                      <div key={h.rental_id} style={styles.ownerHoldRow}>
                        <span style={{ flex: "1 1 160px", minWidth: 0, fontSize: "0.85em", color: "var(--admin-text-main)" }}>
                          🏠 소유자 보관 · {h.renter_name || game.owner || "소유자"}
                          {h.borrowed_at && <span style={{ color: "var(--admin-text-sub)" }}> · {new Date(h.borrowed_at).toLocaleDateString('ko-KR')}부터</span>}
                        </span>
                        <div className="admin-btn-row">
                          <button onClick={() => handleOwnerReturn(game, h)} style={actionBtnStyle("#16a085")}>↩️ 돌아옴</button>
                          <button onClick={() => handleRetire(game, h)} style={actionBtnStyle("#7f8c8d")}>떠난 게임으로</button>
                        </div>
                      </div>
                    ))}
                  </div>
                )}

                {game.retired_at && (
                  <div style={{ marginTop: "8px", fontSize: "0.85em", color: "var(--admin-text-sub)" }}>
                    떠난 날 {new Date(game.retired_at).toLocaleDateString('ko-KR')} · 부원 목록에서 빠짐 (상세 주소는 열림)
                  </div>
                )}
              </div>

              {/* 상태별 버튼 로직 [IMPROVED] */}
              {/* 현장 처리 버튼을 앞에 둔다 — 폰에서 줄이 넘어가도 첫 줄에 보이게. 삭제는 맨 끝으로 떼어 둔다 */}
              <div className="admin-btn-row">
                {/* 1. 수령/취소 (예약이 있는 경우) */}
                {((game.rentals && game.rentals.some(r => r.type === 'DIBS')) || game.status === '예약됨') && (
                  <>
                    <button onClick={() => handleReceive(game)} style={actionBtnStyle("#2980b9")} title="해당 사용자의 모든 예약 수령">
                      {game.rentals?.filter(r => r.type === 'DIBS').length > 1 ? "🤝 일괄수령" : "🤝 수령"}
                    </button>
                    <button onClick={() => handleCancelDibs(game)} style={actionBtnStyle("#c0392b")}>🚫 취소</button>
                  </>
                )}

                {/* 2. 반납/분실 및 연장 (대여 중인 건이 있고, 예약된 건이 없는 경우) */}
                {(!game.rentals || !game.rentals.some(r => r.type === 'DIBS')) &&
                  ((game.rentals && game.rentals.some(r => r.type === 'RENT' && !r.returned_at)) || game.active_rental_count > 0) && (
                    <>
                      <button onClick={() => handleExtend(game)} style={actionBtnStyle("#8e44ad")} title="해당 사용자의 모든 대여 연장">
                        {game.rentals?.filter(r => r.type === 'RENT' && !r.returned_at).length > 1 ? "📅 일괄연장" : "📅 연장"}
                      </button>
                      <button onClick={() => handleReturn(game)} style={actionBtnStyle("#27ae60")} title="해당 사용자의 모든 대여 반납">
                        {game.rentals?.filter(r => r.type === 'RENT' && !r.returned_at).length > 1 ? "↩️ 일괄반납" : "↩️ 반납"}
                      </button>
                      <button onClick={() => handleMarkLost(game)} style={actionBtnStyle("#7f8c8d")}>⚠️ 분실</button>
                    </>
                  )}

                {/* 3. 현장대여 (재고가 남아있는 경우) */}
                {game.available_count > 0 && (
                  <button onClick={() => handleDirectRent(game)} style={actionBtnStyle("var(--admin-card-bg)")}>✋ 현장대여</button>
                )}

                {/* 4. 소유자 회수 (소유자가 있는 게임 — 남은 재고 또는 빌려 간 건) / 떠난 게임 되살리기 */}
                {game.retired_at ? (
                  <button onClick={() => handleRestore(game)} style={actionBtnStyle("#16a085")}>되살리기</button>
                ) : game.owner?.trim() && (game.available_count > 0 || game.rentals?.some(r => r.type === 'RENT' && !r.returned_at)) && (
                  <button onClick={() => handleOwnerReclaim(game)} style={actionBtnStyle("#16a085")} title="소유자가 가져감 — 연체 대신 소유자 보관으로">🏠 소유자 회수</button>
                )}

                <button onClick={() => handleShowLogs(game)} style={{ ...actionBtnStyle("#2c3e50"), color: "#eee", border: "1px solid #555", padding: "6px 12px", fontSize: "1.1em" }} title="이력 조회" aria-label="이력 조회">📜</button>
                <button onClick={() => openEditModal(game)} style={actionBtnStyle("#8e44ad")}>✏️ 수정</button>
                <button onClick={() => handleDelete(game)} style={{ ...actionBtnStyle("transparent"), color: "#e74c3c", border: "1px solid #e74c3c", padding: "6px 10px", marginLeft: "auto" }} title="게임 삭제" aria-label="게임 삭제">🗑️</button>
              </div>
            </div>
            );
          })}
        </div>
      )}

      {/* 공통 모달 사용 (수정용) */}
      <GameFormModal
        isOpen={isEditModalOpen}
        onClose={() => setIsEditModalOpen(false)}
        initialData={targetGame}
        onSubmit={handleEditSubmit}
        games={games} // 본판 연결 후보
        gamesLoading={loading}
        title="✏️ 게임 정보 수정"
      />

      {isLogModalOpen && (
        <div style={styles.modalOverlay}>
          <div className="admin-modal-scroll" style={styles.modalContent}>
            <h3 style={{ marginTop: 0, marginBottom: "15px", borderBottom: "1px solid var(--admin-border)", paddingBottom: "10px", display: "flex", justifyContent: "space-between", alignItems: "center", gap: "8px" }}>
              <span style={{ minWidth: 0, overflowWrap: "anywhere" }}>📜 [{logGameName}] 대여 이력</span>
              <button onClick={() => setIsLogModalOpen(false)} aria-label="닫기" style={{ background: "none", border: "none", fontSize: "1.2em", cursor: "pointer", color: "var(--admin-text-main)", padding: "6px 10px", flexShrink: 0 }}>✖️</button>
            </h3>

            {/* [NEW] 로그 필터 및 검색 컨트롤 */}
            <div style={{ marginBottom: "15px", padding: "10px", background: "var(--admin-bg)", borderRadius: "8px", border: "1px solid var(--admin-border)", display: "flex", flexWrap: "wrap", gap: "10px", alignItems: "center" }}>
              {/* 1. 검색창 (전체 모드일 때만 활용도가 높지만 항상 보여줌) */}
              <input
                type="text"
                placeholder="게임명 검색..."
                value={logSearchInput}
                onChange={(e) => setLogSearchInput(e.target.value)}
                style={{ padding: "8px", borderRadius: "5px", border: "1px solid var(--admin-border)", background: "var(--admin-card-bg)", color: "var(--admin-text-main)", flex: "1", minWidth: "150px" }}
              />

              {/* 2. 다중 선택 필터 */}
              <div style={{ display: "flex", gap: "15px", flexWrap: "wrap", fontSize: "0.9em", userSelect: "none" }}>
                <label style={{ display: "flex", alignItems: "center", gap: "5px", cursor: "pointer", color: logFilters.RENT ? "#e74c3c" : "var(--admin-text-sub)" }}>
                  <input type="checkbox" checked={logFilters.RENT} onChange={() => setLogFilters(prev => ({ ...prev, RENT: !prev.RENT }))} />
                  대여
                </label>
                <label style={{ display: "flex", alignItems: "center", gap: "5px", cursor: "pointer", color: logFilters.RETURN ? "#2ecc71" : "var(--admin-text-sub)" }}>
                  <input type="checkbox" checked={logFilters.RETURN} onChange={() => setLogFilters(prev => ({ ...prev, RETURN: !prev.RETURN }))} />
                  반납
                </label>
                <label style={{ display: "flex", alignItems: "center", gap: "5px", cursor: "pointer", color: logFilters.DIBS ? "#3498db" : "var(--admin-text-sub)" }}>
                  <input type="checkbox" checked={logFilters.DIBS} onChange={() => setLogFilters(prev => ({ ...prev, DIBS: !prev.DIBS }))} />
                  찜(예약)
                </label>
                <label style={{ display: "flex", alignItems: "center", gap: "5px", cursor: "pointer", color: logFilters.CANCEL ? "#e67e22" : "var(--admin-text-sub)" }}>
                  <input type="checkbox" checked={logFilters.CANCEL} onChange={() => setLogFilters(prev => ({ ...prev, CANCEL: !prev.CANCEL }))} />
                  취소/만료
                </label>
                <label style={{ display: "flex", alignItems: "center", gap: "5px", cursor: "pointer", color: logFilters.OTHER ? "#95a5a6" : "var(--admin-text-sub)" }}>
                  <input type="checkbox" checked={logFilters.OTHER} onChange={() => setLogFilters(prev => ({ ...prev, OTHER: !prev.OTHER }))} />
                  기타
                </label>
              </div>
            </div>

            {/* 세로·가로 스크롤을 한 컨테이너가 담당 → thead sticky 와 가로 스크롤이 같이 동작 */}
            <div className="admin-table-wrap" style={{ maxHeight: "60vh", overflow: "auto", fontSize: "0.9em" }}>
              {(() => {
                // [NEW] 필터링 적용 로직
                const filteredLogs = gameLogs.filter(log => {
                  // 1. 검색어 필터 (게임명)
                  if (logSearchTerm && log.gameName) {
                    const searchClean = logSearchTerm.replace(/\s+/g, "").toLowerCase();
                    const nameClean = log.gameName.replace(/\s+/g, "").toLowerCase();
                    if (!nameClean.includes(searchClean)) return false;
                  }

                  // 2. 타입 필터
                  const t = log.type || "";
                  if (t === "RENT" && !logFilters.RENT) return false;
                  if (t === "RETURN" && !logFilters.RETURN) return false;
                  if (t === "DIBS" && !logFilters.DIBS) return false;
                  if ((t.includes("CANCEL") || t.includes("EXPIRED")) && !logFilters.CANCEL) return false;
                  if (!["RENT", "RETURN", "DIBS"].includes(t) && !t.includes("CANCEL") && !t.includes("EXPIRED") && !logFilters.OTHER) return false;

                  return true;
                });

                if (gameLogs.length === 0) {
                  return <p style={{ textAlign: "center", color: "var(--admin-text-sub)", padding: "20px" }}>기록이 없습니다.</p>;
                }

                if (filteredLogs.length === 0) {
                  return <p style={{ textAlign: "center", color: "var(--admin-text-sub)", padding: "20px" }}>선택한 조건에 맞는 결과가 없습니다.</p>;
                }

                return (
                  <table className="admin-table">
                    <thead style={{ position: "sticky", top: 0, background: "var(--admin-card-bg)", zIndex: 1 }}>
                      <tr style={{ textAlign: "left", borderBottom: "2px solid var(--admin-border)" }}>
                        <th style={{ padding: "10px", minWidth: "110px", color: "var(--admin-text-sub)" }}>날짜</th>
                        <th style={{ padding: "10px", minWidth: "60px", color: "var(--admin-text-sub)", textAlign: "center" }}>행동</th>
                        {/* 전체 보기 모드일 때만 게임명 표시 */}
                        {logGameName === "전체" && (
                          <th style={{ padding: "10px", minWidth: "120px", color: "var(--admin-text-sub)" }}>게임명</th>
                        )}
                        <th style={{ padding: "10px", color: "var(--admin-text-sub)" }}>내용</th>
                        <th style={{ padding: "10px", minWidth: "130px", color: "var(--admin-text-sub)" }}>대여자 정보</th>
                      </tr>
                    </thead>
                    <tbody>
                      {filteredLogs.map((log, idx) => {
                        // details(value)가 객체인 경우와 문자열인 경우를 모두 처리 (JSONB 호환성)
                        let valStr = "";
                        if (log.value && typeof log.value === 'object') {
                          // 객체(JSONB)인 경우: message, status, query 등 상황에 맞는 값 추출
                          valStr = log.value.message || log.value.status || log.value.query || JSON.stringify(log.value);
                        } else {
                          valStr = String(log.value || "");
                        }

                        let mainText = valStr;
                        let userInfo = log.userName || null;
                        let userPhone = log.userPhone || null;
                        let isNonMember = false;

                        if (valStr.includes("→ [")) {
                          const parts = valStr.split("→ [");
                          mainText = parts[0].trim();
                          userInfo = userInfo || parts[1].replace("]", "").trim();
                        } else if (valStr === "Kiosk Pickup") {
                          mainText = "키오스크 대여/수령";
                        } else if (valStr === "User reserved game") {
                          mainText = "사용자 찜(예약)";
                        } else if (valStr === "User cancelled dibs") {
                          mainText = "사용자 찜 취소";
                        } else if (valStr === "ADMIN RETURN") {
                          mainText = "관리자 반납 처리";
                        } else if (log.type === "RENT" && valStr.trim() !== "" && valStr !== "일괄처리") {
                          if (!userInfo) {
                            mainText = "현장 대여 (수기)";
                            userInfo = valStr;
                            isNonMember = true;
                          }
                        }

                        // 행동 뱃지 색상 및 텍스트 결정
                        let badgeBg = "#95a5a6";
                        let badgeText = log.type;
                        if (log.type === "RENT") { badgeBg = "#e74c3c"; badgeText = "대여"; }
                        else if (log.type === "RETURN") { badgeBg = "#2ecc71"; badgeText = "반납"; }
                        else if (log.type === "DIBS") { badgeBg = "#3498db"; badgeText = "찜"; }
                        else if (log.type?.includes("CANCEL") || log.type?.includes("EXPIRED")) { badgeBg = "#e67e22"; badgeText = "취소/만료"; }

                        return (
                          <tr key={idx} style={{ borderBottom: "1px solid var(--admin-border)", background: idx % 2 === 0 ? "transparent" : "rgba(255,255,255,0.02)" }}>
                            <td style={{ padding: "10px 5px", color: "var(--admin-text-sub)", fontSize: "0.85em", minWidth: "80px" }}>
                              {(() => {
                                const dateStr = String(log.date || "");
                                try {
                                  const date = new Date(dateStr);
                                  if (!isNaN(date.getTime())) {
                                    return date.toLocaleString('ko-KR', {
                                      timeZone: 'Asia/Seoul',
                                      year: 'numeric', month: '2-digit', day: '2-digit',
                                      hour: '2-digit', minute: '2-digit', hour12: false
                                    });
                                  }
                                } catch (e) { }
                                return dateStr.replace(/:[0-9]{2}$/, "").replace("AM", "").replace("PM", "").trim();
                              })()}
                            </td>
                            <td style={{ padding: "10px 5px", textAlign: "center" }}>
                              <span style={{
                                padding: "4px 8px",
                                borderRadius: "4px",
                                fontSize: "0.8em",
                                fontWeight: "bold",
                                color: "white",
                                display: "inline-block",
                                minWidth: "40px",
                                background: badgeBg
                              }}>
                                {badgeText}
                              </span>
                            </td>

                            {/* 전체 보기 모드일 때만 게임명 표시 */}
                            {logGameName === "전체" && (
                              <td className="wrap" style={{ padding: "10px 5px", color: "var(--admin-primary)", fontWeight: "bold", fontSize: "0.95em", minWidth: "120px" }}>
                                {log.gameName || "-"}
                              </td>
                            )}

                            <td className="wrap" style={{ padding: "10px 5px", color: "var(--admin-text-main)" }}>
                              {mainText}
                            </td>
                            <td className="wrap" style={{ padding: "10px 5px", minWidth: "130px" }}>
                              {userInfo ? (
                                <div style={{
                                  fontSize: "0.9em",
                                  color: isNonMember ? "#ccc" : "#0984e3",
                                  fontWeight: "600",
                                  background: isNonMember ? "#333" : "rgba(9, 132, 227, 0.1)",
                                  padding: "4px 8px",
                                  borderRadius: "6px",
                                  display: "inline-block"
                                }}>
                                  👤 {userInfo}
                                  {userPhone && (
                                    <span style={{ fontSize: "0.85em", opacity: 0.8, marginLeft: "6px", fontWeight: "normal" }}>
                                      ({userPhone})
                                    </span>
                                  )}
                                </div>
                              ) : (
                                <span style={{ color: "#555", fontSize: "0.8em" }}>-</span>
                              )}
                            </td>
                          </tr>
                        );
                      })}
                    </tbody>
                  </table>
                );
              })()}
            </div>

            <div style={{ marginTop: "20px", textAlign: "right" }}>
              <button
                onClick={() => setIsLogModalOpen(false)}
                style={styles.cancelBtn}
                onMouseEnter={(e) => {
                  e.target.style.backgroundColor = 'rgba(108, 117, 125, 1)';
                  e.target.style.transform = 'translateY(-1px)';
                }}
                onMouseLeave={(e) => {
                  e.target.style.backgroundColor = 'rgba(108, 117, 125, 0.9)';
                  e.target.style.transform = 'translateY(0)';
                }}
                onMouseDown={(e) => {
                  e.target.style.transform = 'translateY(0) scale(0.98)';
                }}
                onMouseUp={(e) => {
                  e.target.style.transform = 'translateY(-1px)';
                }}
              >
                ✕ 닫기
              </button>
            </div>
          </div>
        </div>
      )}

      {/* [NEW] Confirm 모달 */}
      <ConfirmModal
        isOpen={confirmModal.isOpen}
        onClose={closeConfirmModal}
        onConfirm={confirmModal.onConfirm}
        title={confirmModal.title}
        message={confirmModal.message}
        type={confirmModal.type}
      />
      {/* 값 입력 모달 (window.prompt 대체) */}
      <PromptModal
        isOpen={promptModal.isOpen}
        onClose={closePromptModal}
        onConfirm={(v) => promptModal.onConfirm && promptModal.onConfirm(v)}
        title={promptModal.title}
        message={promptModal.message}
        defaultValue={promptModal.defaultValue}
        placeholder={promptModal.placeholder}
        inputType={promptModal.inputType}
        min={promptModal.min}
        max={promptModal.max}
      />
      {/* [NEW] 유저 선택 모달 (분리됨) */}
      <UserSelectModal
        isOpen={userSelectModal.isOpen}
        onClose={() => setUserSelectModal({ ...userSelectModal, isOpen: false })}
        candidates={userSelectModal.candidates}
        onSelectUser={(u) => {
          setUserSelectModal({ ...userSelectModal, isOpen: false });
          // actionType에 따라 분기 처리
          if (userSelectModal.actionType === 'receive') {
            proceedReceiveWithUser(userSelectModal.game, userSelectModal.renterNameInput, u);
          } else {
            proceedRentWithUser(userSelectModal.game, userSelectModal.renterNameInput, u);
          }
        }}
        onSelectManual={() => {
          setUserSelectModal({ ...userSelectModal, isOpen: false });
          // [FIX] 수령 흐름에서는 수기 진행도 수령 경로로 — 대여 생성 경로로 빠지면 찜이 안 닫히고 중복 대여 발생
          if (userSelectModal.actionType === 'receive') {
            proceedReceiveWithUser(userSelectModal.game, userSelectModal.renterNameInput, null);
          } else {
            proceedRentWithUser(userSelectModal.game, userSelectModal.renterNameInput, null);
          }
        }}
      />

      {/* 처음 쓰는 운영진 안내 — 예전엔 「오늘의 할 일」 안에 있었다 (10/12 공간 절약으로 탭 맨 아래로) */}
      <details className="admin-first-tips">
        <summary>📘 처음 사용하시나요? (클릭해서 펼치기)</summary>
        <ul>
          <li><b>대여/반납:</b> 게임 카드의 버튼으로 처리합니다. 연체는 맨 위 알림의 「대여자별 처리」에서 사람별로 묶어 볼 수 있습니다.</li>
          <li><b>회원 문의:</b> 📢 신고/신청 관리 탭에서 먼저 확인하세요.</li>
          <li><b>1주차 무료 대여:</b> 🆓 무료 대여·회비 탭에서 출근·퇴근, 전체 회원 대여 허용과 홈 배너를 관리합니다.</li>
          <li><b>위험한 작업</b> (학기 초기화, 권한 변경 등)은 ⚙️ 시스템 설정 · 👥 회원 관리에 있습니다. 두 번 확인하고 실행하세요.</li>
          <li><b>문제가 생기면:</b> 브라우저에서 <kbd>F12</kbd> → Console 탭을 열어 빨간 에러 메시지를 캡처해 개발자에게 전달해주세요.</li>
        </ul>
      </details>
    </div>
  );
}

const actionBtnStyle = (bgColor) => ({ padding: "6px 12px", border: "1px solid rgba(255,255,255,0.1)", background: bgColor, color: "white", borderRadius: "6px", cursor: "pointer", fontSize: "0.85em", fontWeight: "bold", boxShadow: "0 2px 4px rgba(0,0,0,0.2)" });
const styles = {
  // admin-card class replaces styles.card
  statusBadge: { marginLeft: "8px", fontSize: "0.8em", padding: "2px 8px", borderRadius: "12px", color: "white" },
  ownerHoldRow: { display: "flex", flexWrap: "wrap", alignItems: "center", gap: "8px", padding: "8px 10px", borderRadius: "6px", background: "rgba(22, 160, 133, 0.12)", border: "1px solid rgba(22, 160, 133, 0.4)" },

  modalOverlay: {
    position: "fixed",
    top: 0,
    left: 0,
    right: 0,
    bottom: 0,
    width: "100%",
    height: "100%",
    background: "rgba(0,0,0,0.8)",
    display: "flex",
    alignItems: "center",
    justifyContent: "center",
    zIndex: 9999
  },
  // maxHeight/overflow 는 .admin-modal-scroll 클래스가 담당 (85dvh, 모바일 주소창 대응)
  modalContent: { background: "var(--admin-card-bg)", color: "var(--admin-text-main)", padding: "20px", borderRadius: "15px", width: "95%", maxWidth: "800px", boxSizing: "border-box", boxShadow: "0 5px 20px rgba(0,0,0,0.5)" },
  cancelBtn: { padding: "10px 20px", borderRadius: "8px", border: "1px solid rgba(255, 255, 255, 0.2)", background: "rgba(108, 117, 125, 0.9)", color: "white", fontWeight: "600", cursor: "pointer", transition: "all 0.3s cubic-bezier(0.4, 0, 0.2, 1)", boxShadow: "0 2px 8px rgba(0, 0, 0, 0.15)" },
  contactPopover: {
    position: "absolute",
    top: "calc(100% + 4px)",
    left: 0,
    background: "var(--admin-card-bg)",
    border: "1px solid var(--admin-border)",
    padding: "10px 12px",
    borderRadius: "8px",
    boxShadow: "0 6px 16px rgba(0,0,0,0.4)",
    minWidth: "220px",
    maxWidth: "calc(100vw - 32px)",
    zIndex: 50,
  },
  // 좁은 화면(600px 미만): 앵커 위치와 무관하게 화면 하단 시트로 표시
  contactSheet: {
    position: "fixed",
    left: "12px",
    right: "12px",
    bottom: "12px",
    background: "var(--admin-card-bg)",
    border: "1px solid var(--admin-border)",
    padding: "12px 14px",
    borderRadius: "10px",
    boxShadow: "0 -6px 20px rgba(0,0,0,0.5)",
    zIndex: 60,
    maxHeight: "60vh",
    overflowY: "auto",
  },
  contactRow: {
    padding: "6px 0",
    fontSize: "0.9em",
    borderBottom: "1px dashed var(--admin-border)",
  },
};

export default DashboardTab;
