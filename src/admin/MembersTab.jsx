// src/admin/MembersTab.jsx
// 회원 관리 탭 - 회원 목록, 정렬, 검색, 회비 상태 관리, 비밀번호 재설정

import { useState, useEffect, useMemo } from 'react';
import { fetchUsers, fetchUserProfile } from '../api';
import { updatePaymentStatus, updateUserProfile, updateUserRoles, resetUserPassword } from '../api_members';
import { useToast } from '../contexts/ToastContext';
import ConfirmModal from '../components/ConfirmModal';
import DuesProofsCard from './DuesProofsCard';
import { DEFAULT_SEMESTER, getCurrentSemester, compareSemester } from '../constants';

// 회원 분류 상수/로직 (탭 필터용)
const EXEMPT_ROLES = ['admin', 'executive', 'payment_exempt'];

const classifyMember = (member, currentSemester) => {
    if (member.status === 'withdrawn') return 'withdrawn';
    const roles = member.roles || [];
    if (roles.some(r => EXEMPT_ROLES.includes(r))) return 'exempt';
    if (member.is_paid) return 'paid';
    if (!member.last_paid_semester) return 'free_rental';
    if (compareSemester(member.last_paid_semester, currentSemester) < 0) return 'dropout';
    return 'dropout';
};

const TABS = [
    { key: 'all',         label: '전체',     emoji: '👥', color: '#95a5a6' },
    { key: 'paid',        label: '정회원',   emoji: '✅', color: '#27ae60' },
    { key: 'free_rental', label: '무료대여', emoji: '🆓', color: '#7f8c8d' },
    { key: 'dropout',     label: '드롭아웃', emoji: '⚠️', color: '#e67e22' },
    { key: 'exempt',      label: '면제',     emoji: '🎖️', color: '#3498db' },
    { key: 'withdrawn',   label: '탈퇴',     emoji: '🚪', color: '#e74c3c' },
];

// 헬퍼: 역할 이름 표시
const getRoleDisplayName = (roleKey) => {
    switch (roleKey) {
        case 'admin': return '👑 관리자';
        case 'executive': return '⭐️ 운영진';
        case 'payment_exempt': return '🎖️ 회비 면제';
        case 'tester': return '🛠 개발자';
        case 'member': return '일반 회원';
        default: return roleKey;
    }
};

// 헬퍼: 역할 배지 스타일
const getRoleBadgeStyle = (roleKey) => {
    const baseStyle = {
        padding: '2px 8px',
        borderRadius: '12px',
        fontSize: '0.75em',
        fontWeight: 'bold',
        display: 'inline-block'
    };

    switch (roleKey) {
        case 'admin':
            return { ...baseStyle, background: '#e74c3c', color: 'white' };
        case 'executive':
            return { ...baseStyle, background: '#f39c12', color: 'white' };
        case 'payment_exempt':
            return { ...baseStyle, background: '#3498db', color: 'white' };
        case 'tester':
            return { ...baseStyle, background: '#8e44ad', color: 'white' };
        default:
            return { ...baseStyle, background: '#95a5a6', color: 'white' };
    }
};
// 헬퍼: 활동 학기(기수) 계산
const calculateDuration = (joinedSemester) => {
    if (!joinedSemester) return '-';
    try {
        const [joinYearStr, joinSemStr] = joinedSemester.split('-');
        const joinYear = parseInt(joinYearStr);
        const joinSem = parseInt(joinSemStr);

        const now = new Date();
        const currentYear = now.getFullYear();
        const currentMonth = now.getMonth() + 1; // 1-12
        const currentSem = currentMonth <= 6 ? 1 : 2;

        if (isNaN(joinYear) || isNaN(joinSem)) return '-';

        const diff = (currentYear - joinYear) * 2 + (currentSem - joinSem) + 1;
        if (diff <= 0) return '가입 대기'; // 미래?
        return `${diff}학기차`; // (${joinYear}-${joinSem}~)
    } catch (e) {
        return '-';
    }
};

function MembersTab({ users, onUsersReload }) {
    const { showToast } = useToast();
    const [members, setMembers] = useState([]);
    const [loading, setLoading] = useState(true);
    const [searchTerm, setSearchTerm] = useState('');
    const [sortBy, setSortBy] = useState('name'); // 'name', 'student_id', 'is_paid'
    const [sortOrder, setSortOrder] = useState('asc'); // 'asc', 'desc'
    const [categoryFilter, setCategoryFilter] = useState('all'); // 탭 필터 (TABS.key)
    const [memberRoles, setMemberRoles] = useState({}); // { userId: ['admin', 'payment_exempt'] }
    // [FIXED] 초기 상태에 tempSemester, tempPhone 추가하여 일관성 확보
    const [roleEditModal, setRoleEditModal] = useState({
        isOpen: false,
        member: null,
        selectedRoles: [],
        tempSemester: '',
        tempPhone: ''
    });

    // Confirm 모달 상태
    const [confirmModal, setConfirmModal] = useState({
        isOpen: false,
        title: '',
        message: '',
        onConfirm: null,
        type: 'info'
    });
    // 비밀번호 초기화 결과 — 임시 비밀번호는 이 모달에서만 한 번 보여주고 닫으면 버린다
    const [resetResult, setResetResult] = useState(null); // { name, tempPassword }

    const showConfirmModal = (title, message, onConfirm, type = 'info') => {
        setConfirmModal({ isOpen: true, title, message, onConfirm, type });
    };

    const closeConfirmModal = () => {
        setConfirmModal({ isOpen: false, title: '', message: '', onConfirm: null, type: 'info' });
    };

    const applyMembers = (data) => {
        setMembers(data || []);

        const rolesMap = {};
        if (data) {
            data.forEach(member => {
                rolesMap[member.id] = member.roles || [];
            });
        }
        setMemberRoles(rolesMap);
    };

    // 회원 목록 로드
    const loadMembers = async () => {
        setLoading(true);
        try {
            const data = await fetchUsers();
            applyMembers(data);
        } catch (e) {
            console.error('[MembersTab] 회원 목록 로딩 실패:', e);
            showToast('회원 목록 로딩 실패', { type: 'error' });
        } finally {
            setLoading(false);
        }
    };

    const refreshMembers = async () => {
        if (!onUsersReload) {
            await loadMembers();
            return;
        }

        setLoading(true);
        try {
            const data = await onUsersReload();
            applyMembers(data);
        } finally {
            setLoading(false);
        }
    };

    useEffect(() => {
        if (Array.isArray(users)) {
            applyMembers(users);
            setLoading(false);
        } else {
            loadMembers();
        }
    }, [users]);

    // 정렬 처리
    const handleSort = (field) => {
        if (sortBy === field) {
            setSortOrder(sortOrder === 'asc' ? 'desc' : 'asc');
        } else {
            setSortBy(field);
            setSortOrder('asc');
        }
    };

    // 현재 학기 (렌더마다 재계산 불필요 — 컴포넌트 수명동안 고정으로 충분)
    const currentSemester = useMemo(() => getCurrentSemester(), []);

    // 각 분류별 회원 수 (검색어 무관)
    const categoryCounts = useMemo(() => {
        const acc = { all: 0, paid: 0, free_rental: 0, dropout: 0, exempt: 0, withdrawn: 0 };
        members.forEach(m => {
            const cat = classifyMember(m, currentSemester);
            acc[cat]++;
            if (cat !== 'withdrawn') acc.all++;
        });
        return acc;
    }, [members, currentSemester]);

    // 필터링 및 정렬된 회원 목록 (useMemo로 최적화)
    const filteredAndSortedMembers = useMemo(() => {
        return members
            .filter(member => {
                const cat = classifyMember(member, currentSemester);
                // 1. 카테고리 필터
                if (categoryFilter === 'all') {
                    if (cat === 'withdrawn') return false; // 전체 탭에선 탈퇴 제외
                } else if (cat !== categoryFilter) {
                    return false;
                }
                // 2. 검색어 필터
                if (!searchTerm) return true;
                const term = searchTerm.toLowerCase();
                return (
                    member.name?.toLowerCase().includes(term) ||
                    member.student_id?.toLowerCase().includes(term)
                );
            })
            .sort((a, b) => {
                // 이번 학기 신규 가입자는 정렬 기준과 무관하게 항상 최상단 고정
                const aNew = a.joined_semester === currentSemester ? 1 : 0;
                const bNew = b.joined_semester === currentSemester ? 1 : 0;
                if (aNew !== bNew) return bNew - aNew;

                let aVal, bVal;

                if (sortBy === 'name') {
                    aVal = a.name || '';
                    bVal = b.name || '';
                    return sortOrder === 'asc'
                        ? aVal.localeCompare(bVal, 'ko')
                        : bVal.localeCompare(aVal, 'ko');
                } else if (sortBy === 'student_id') {
                    aVal = a.student_id || '';
                    bVal = b.student_id || '';
                    return sortOrder === 'asc'
                        ? aVal.localeCompare(bVal)
                        : bVal.localeCompare(aVal);
                } else if (sortBy === 'is_paid') {
                    aVal = a.is_paid ? 1 : 0;
                    bVal = b.is_paid ? 1 : 0;
                    return sortOrder === 'asc' ? aVal - bVal : bVal - aVal;
                }
                return 0;
            });
    }, [members, searchTerm, sortBy, sortOrder, categoryFilter, currentSemester]);

    // 회비 납부 상태 토글
    const handleTogglePayment = async (member) => {
        const newStatus = !member.is_paid;
        showConfirmModal(
            '회비 상태 변경',
            `${member.name}님의 회비 납부 상태를 '${newStatus ? '납부 완료' : '미납'}' (으)로 변경하시겠습니까?`,
            async () => {
                try {
                    await updatePaymentStatus(member.id, newStatus);
                    showToast('회비 상태가 변경되었습니다.', { type: 'success' });
                    refreshMembers();
                } catch (e) {
                    console.error('[MembersTab] 회비 상태 변경 실패:', e);
                    showToast('회비 상태 변경 실패: ' + e.message, { type: 'error' });
                }
            },
            'warning'
        );
    };

    const handleResetPassword = (member) => {
        showConfirmModal(
            '비밀번호 초기화',
            `${member.name}님의 비밀번호를 임시 비밀번호로 초기화하시겠습니까?\n지금 로그인된 기기에서도 로그아웃됩니다. (되돌릴 수 없습니다)`,
            async () => {
                try {
                    const result = await resetUserPassword(member.id);
                    setResetResult({ name: member.name, tempPassword: result.temp_password });
                } catch (e) {
                    console.error('[MembersTab] 비밀번호 초기화 실패:', e);
                    showToast('비밀번호 초기화 실패: ' + e.message, { type: 'error' });
                }
            },
            'warning'
        );
    };

    const copyTempPassword = async () => {
        if (!resetResult) return;
        try {
            await navigator.clipboard.writeText(resetResult.tempPassword);
            showToast('임시 비밀번호를 복사했습니다.', { type: 'success' });
        } catch {
            showToast('복사하지 못했습니다. 화면의 값을 직접 전달해주세요.', { type: 'warning' });
        }
    };

    // [Fix] 누락된 역할 편집 핸들러 함수들 추가
    const handleOpenRoleEdit = async (member) => {
        try {
            // [Optimized] 상세 정보(전화번호 등)는 편집 시에만 개별 로드
            const profile = await fetchUserProfile(member.id);
            const currentRoles = memberRoles[member.id] || [];
            setRoleEditModal({
                isOpen: true,
                member: member,
                selectedRoles: [...currentRoles],
                tempSemester: profile?.joined_semester || member.joined_semester || '',
                tempPhone: profile?.phone || ''
            });
        } catch (e) {
            console.error('[MembersTab] 회원 상세 정보 로드 실패:', e);
            showToast('회원 상세 정보 로드 실패', { type: 'error' });
        }
    };

    const handleCloseRoleEdit = () => {
        setRoleEditModal({ isOpen: false, member: null, selectedRoles: [], tempSemester: '', tempPhone: '' });
    };

    const handleToggleRole = (roleKey) => {
        setRoleEditModal(prev => {
            const roles = prev.selectedRoles.includes(roleKey)
                ? prev.selectedRoles.filter(r => r !== roleKey)
                : [...prev.selectedRoles, roleKey];
            return { ...prev, selectedRoles: roles };
        });
    };

    const handleSaveRoles = async () => {
        if (!roleEditModal.member) return;
        try {
            await updateUserRoles(roleEditModal.member.id, roleEditModal.selectedRoles);

            // 면제 역할이 포함된 경우 is_paid를 자동으로 true로 업데이트
            const hasExemptRole = roleEditModal.selectedRoles.some(r => EXEMPT_ROLES.includes(r));
            if (hasExemptRole && !roleEditModal.member.is_paid) {
                await updatePaymentStatus(roleEditModal.member.id, true);
                showToast('역할이 수정되었고, 회비 면제로 인해 납부 상태가 자동으로 업데이트되었습니다.', { type: 'success' });
            } else {
                showToast('역할이 수정되었습니다.', { type: 'success' });
            }

            // 목록 갱신
            refreshMembers();
            handleCloseRoleEdit();
        } catch (e) {
            console.error('[MembersTab] 역할 수정 실패:', e);
            showToast('역할 수정 실패: ' + e.message, { type: 'error' });
        }
    };

    return (
        <div>
            <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', marginBottom: '15px' }}>
                <h3 style={{ margin: 0 }}>👥 회원 관리 (총 {members.length}명)</h3>
                <button onClick={loadMembers} style={styles.refreshBtn}>🔄 새로고침</button>
            </div>

            {/* 회비 캡처 인증 — 승인·되돌리기 뒤 아래 회원 목록을 다시 읽는다 */}
            <DuesProofsCard onChanged={loadMembers} />

            {/* 분류 탭 바 */}
            <div style={styles.tabBar}>
                {TABS.map(tab => {
                    const active = categoryFilter === tab.key;
                    return (
                        <button
                            key={tab.key}
                            onClick={() => setCategoryFilter(tab.key)}
                            style={{
                                ...styles.tabBtn,
                                background: active ? tab.color : 'var(--admin-card-bg)',
                                color: active ? 'white' : 'var(--admin-text-main)',
                                border: `1px solid ${active ? tab.color : 'var(--admin-border)'}`
                            }}
                        >
                            <span>{tab.emoji} {tab.label}</span>
                            <span style={{
                                ...styles.tabCount,
                                background: active ? 'rgba(255,255,255,0.25)' : 'rgba(0,0,0,0.2)',
                                color: active ? 'white' : 'var(--admin-text-sub)'
                            }}>
                                {categoryCounts[tab.key] ?? 0}
                            </span>
                        </button>
                    );
                })}
            </div>

            {/* 검색 및 필터 */}
            <div style={styles.filterBar}>
                <input
                    type="text"
                    placeholder="🔍 이름, 학번 검색..."
                    value={searchTerm}
                    onChange={(e) => setSearchTerm(e.target.value)}
                    className="admin-input"
                    style={{ flex: 1, maxWidth: '400px' }}
                />
                <div style={{ display: 'flex', gap: '10px', alignItems: 'center' }}>
                    <span style={{ color: 'var(--admin-text-sub)', fontSize: '0.9em' }}>정렬:</span>
                    <select
                        value={sortBy}
                        onChange={(e) => setSortBy(e.target.value)}
                        className="admin-select"
                        style={{ padding: '8px' }}
                        aria-label="회원 목록 정렬 기준"
                    >
                        <option value="name">이름순</option>
                        <option value="student_id">학번순</option>
                        <option value="is_paid">회비 납부 여부</option>
                    </select>
                    <button
                        onClick={() => setSortOrder(sortOrder === 'asc' ? 'desc' : 'asc')}
                        style={styles.sortBtn}
                        title={sortOrder === 'asc' ? '오름차순' : '내림차순'}
                    >
                        {sortOrder === 'asc' ? '▲' : '▼'}
                    </button>
                </div>
            </div>

            {/* 회원 목록 테이블 */}
            {loading ? (
                <div style={{ textAlign: 'center', padding: '40px', color: 'var(--admin-text-sub)' }}>
                    로딩 중... ⏳
                </div>
            ) : (
                <div className="admin-table-wrap">
                    <table className="admin-table admin-table-cards">
                        <thead>
                            <tr>
                                <th onClick={() => handleSort('name')} style={{ cursor: 'pointer' }}>
                                    이름 {sortBy === 'name' && (sortOrder === 'asc' ? '▲' : '▼')}
                                </th>
                                <th onClick={() => handleSort('student_id')} style={{ cursor: 'pointer' }}>
                                    학번 {sortBy === 'student_id' && (sortOrder === 'asc' ? '▲' : '▼')}
                                </th>
                                <th>활동 기간</th>
                                <th>역할</th>
                                <th onClick={() => handleSort('is_paid')} style={{ cursor: 'pointer' }}>
                                    회비 {sortBy === 'is_paid' && (sortOrder === 'asc' ? '▲' : '▼')}
                                </th>
                                <th>액션</th>
                            </tr>
                        </thead>
                        <tbody>
                            {filteredAndSortedMembers.length === 0 ? (
                                <tr>
                                    <td colSpan="6" style={{ textAlign: 'center', padding: '40px', color: 'var(--admin-text-sub)' }}>
                                        검색 결과가 없습니다.
                                    </td>
                                </tr>
                            ) : (
                                filteredAndSortedMembers.map(member => {
                                    const roles = memberRoles[member.id] || [];
                                    const hasExemption = roles.some(r => ['admin', 'executive', 'payment_exempt'].includes(r));

                                    return (
                                        <tr key={member.id}>
                                            <td className="wrap is-card-title" style={{ fontWeight: 'bold', color: member.status === 'withdrawn' ? '#999' : 'inherit' }}>
                                                {member.name || '-'}
                                                {member.joined_semester === currentSemester && (
                                                    <span
                                                        title="이번 학기 신규 가입 — 입금 확인 필요"
                                                        style={{
                                                            marginLeft: '6px',
                                                            padding: '1px 7px',
                                                            borderRadius: '10px',
                                                            fontSize: '0.7em',
                                                            fontWeight: 'bold',
                                                            background: 'linear-gradient(135deg, #9b59b6, #e91e63)',
                                                            color: 'white',
                                                            verticalAlign: 'middle'
                                                        }}
                                                    >
                                                        🆕 신규
                                                    </span>
                                                )}
                                                {member.joined_semester === currentSemester && (
                                                    <div style={{ fontSize: '0.72em', color: 'var(--admin-text-sub)', fontWeight: 'normal', marginTop: '2px' }}>
                                                        이번 학기 가입 · 입금 확인 필요
                                                    </div>
                                                )}
                                                {member.status === 'withdrawn' && <span style={{ fontSize: '0.8em', color: '#e74c3c', marginLeft: '5px' }}>(탈퇴)</span>}
                                            </td>
                                            <td data-label="학번">{member.student_id || '-'}</td>
                                            <td className="wrap" data-label="활동 기간" style={{ fontSize: '0.9em' }}>
                                                <div style={{ fontWeight: 'bold', color: 'var(--admin-text-main)' }}>{calculateDuration(member.joined_semester)}</div>
                                                <div style={{ fontSize: '0.8em', color: '#7f8c8d' }}>{member.joined_semester || '-'}</div>
                                            </td>
                                            <td className="wrap" data-label="역할">
                                                <div style={{ display: 'flex', gap: '5px', flexWrap: 'wrap', alignItems: 'center' }}>
                                                    {roles.length === 0 ? (
                                                        <span style={{ color: 'var(--admin-text-sub)', fontSize: '0.85em' }}>일반 회원</span>
                                                    ) : (
                                                        roles.map(role => (
                                                            <span key={role} style={getRoleBadgeStyle(role)}>
                                                                {getRoleDisplayName(role)}
                                                            </span>
                                                        ))
                                                    )}
                                                </div>
                                            </td>
                                            <td data-label="회비">
                                                {hasExemption ? (
                                                    <span
                                                        style={{
                                                            padding: '6px 12px',
                                                            borderRadius: '6px',
                                                            background: 'rgba(52, 152, 219, 0.2)',
                                                            color: '#3498db',
                                                            fontWeight: 'bold',
                                                            fontSize: '0.9em',
                                                            display: 'inline-block'
                                                        }}
                                                        title="회비 면제 대상입니다"
                                                    >
                                                        ✨ 면제됨
                                                    </span>
                                                ) : (
                                                    <>
                                                        <button
                                                            onClick={() => handleTogglePayment(member)}
                                                            aria-label={`${member.name}님 회비 상태: ${member.is_paid ? '납부 완료' : '미납'}`}
                                                            style={{
                                                                ...styles.paymentBtn,
                                                                background: member.is_paid ? '#27ae60' : '#e74c3c'
                                                            }}
                                                        >
                                                            {member.is_paid ? '✅ 납부' : '❌ 미납'}
                                                        </button>
                                                        {!member.is_paid && member.last_paid_semester && (
                                                            <div style={{ fontSize: '0.75em', color: 'var(--admin-text-sub)', marginTop: '4px' }}>
                                                                최근 납부: {member.last_paid_semester}
                                                            </div>
                                                        )}
                                                    </>
                                                )}
                                            </td>
                                            <td className="is-card-actions" data-label="">
                                                <div className="admin-btn-row">
                                                    <button
                                                        onClick={() => handleOpenRoleEdit(member)}
                                                        style={styles.editBtn}
                                                        title="회원 정보 수정"
                                                    >
                                                        ✏️ 수정
                                                    </button>
                                                    <button
                                                        onClick={() => handleResetPassword(member)}
                                                        aria-label={`${member.name}님 비밀번호 재설정`}
                                                        style={styles.resetBtn}
                                                        title="임시 비밀번호로 초기화"
                                                    >
                                                        🔑 재설정
                                                    </button>
                                                </div>
                                            </td>
                                        </tr>
                                    );
                                })
                            )}
                        </tbody>
                    </table>
                </div>
            )}

            {/* 안내 메시지 */}
            <div style={styles.infoBox}>
                <p><strong>💡 사용 안내:</strong></p>
                <ul style={{ margin: '10px 0', paddingLeft: '20px', lineHeight: '1.6' }}>
                    <li>회비 버튼을 클릭하여 납부 상태를 변경할 수 있습니다.</li>
                    <li>비밀번호 초기화 시 무작위 임시 비밀번호가 한 번만 표시됩니다. 본인에게 전달하고 마이페이지에서 바꾸도록 안내해주세요.</li>
                </ul>
            </div>

            {/* Confirm 모달 */}
            <ConfirmModal
                isOpen={confirmModal.isOpen}
                onClose={closeConfirmModal}
                onConfirm={confirmModal.onConfirm}
                title={confirmModal.title}
                message={confirmModal.message}
                type={confirmModal.type}
            />

            {/* 비밀번호 초기화 결과 모달 */}
            <ConfirmModal
                isOpen={!!resetResult}
                onClose={() => setResetResult(null)}
                onConfirm={copyTempPassword}
                title="비밀번호 초기화 완료"
                message={resetResult ? `${resetResult.name}님의 임시 비밀번호입니다. 이 창을 닫으면 다시 볼 수 없습니다.` : ''}
                confirmText="복사하고 닫기"
                cancelText="닫기"
                subContent={resetResult && (
                    <div>
                        <div style={styles.tempPassword}>{resetResult.tempPassword}</div>
                        <p style={{ margin: '10px 0 0', fontSize: '0.9em', color: 'var(--admin-text-sub)', lineHeight: 1.6 }}>
                            본인에게만 전달하고, 로그인한 뒤 <strong>마이페이지 → 비밀번호 변경</strong>에서 바로 바꾸도록 안내해주세요.
                        </p>
                    </div>
                )}
            />

            {/* 역할 편집 모달 */}
            {roleEditModal.isOpen && (
                <div style={styles.modalOverlay} onClick={handleCloseRoleEdit}>
                    <div className="admin-modal-scroll" style={styles.modalContent} onClick={e => e.stopPropagation()}>
                        <h3 style={{ marginTop: 0, marginBottom: '20px', color: 'var(--admin-text-main)' }}>
                            👤 회원 정보 수정 ({roleEditModal.member?.name})
                        </h3>

                        <div style={{ marginBottom: '20px' }}>
                            <div
                                style={{
                                    ...styles.roleOption,
                                    background: roleEditModal.selectedRoles.includes('admin') ? 'rgba(231, 76, 60, 0.1)' : 'transparent',
                                    borderColor: roleEditModal.selectedRoles.includes('admin') ? '#e74c3c' : 'var(--admin-border)'
                                }}
                                onClick={() => handleToggleRole('admin')}
                            >
                                <input
                                    type="checkbox"
                                    checked={roleEditModal.selectedRoles.includes('admin')}
                                    readOnly
                                    style={styles.roleCheckbox}
                                />
                                <div>
                                    <div style={{ fontWeight: 'bold' }}>👑 관리자 (Admin)</div>
                                    <div style={{ fontSize: '0.8em', color: 'var(--admin-text-sub)' }}>
                                        모든 시스템 권한 보유, 회비 면제
                                    </div>
                                </div>
                            </div>

                            <div
                                style={{
                                    ...styles.roleOption,
                                    background: roleEditModal.selectedRoles.includes('executive') ? 'rgba(243, 156, 18, 0.1)' : 'transparent',
                                    borderColor: roleEditModal.selectedRoles.includes('executive') ? '#f39c12' : 'var(--admin-border)'
                                }}
                                onClick={() => handleToggleRole('executive')}
                            >
                                <input
                                    type="checkbox"
                                    checked={roleEditModal.selectedRoles.includes('executive')}
                                    readOnly
                                    style={styles.roleCheckbox}
                                />
                                <div>
                                    <div style={{ fontWeight: 'bold' }}>⭐️ 운영진 (Executive)</div>
                                    <div style={{ fontSize: '0.8em', color: 'var(--admin-text-sub)' }}>
                                        관리자 권한 보유, 회비 면제
                                    </div>
                                </div>
                            </div>

                            <div
                                style={{
                                    ...styles.roleOption,
                                    background: roleEditModal.selectedRoles.includes('payment_exempt') ? 'rgba(52, 152, 219, 0.1)' : 'transparent',
                                    borderColor: roleEditModal.selectedRoles.includes('payment_exempt') ? '#3498db' : 'var(--admin-border)'
                                }}
                                onClick={() => handleToggleRole('payment_exempt')}
                            >
                                <input
                                    type="checkbox"
                                    checked={roleEditModal.selectedRoles.includes('payment_exempt')}
                                    readOnly
                                    style={styles.roleCheckbox}
                                />
                                <div>
                                    <div style={{ fontWeight: 'bold' }}>🎖️ 회비 면제</div>
                                </div>
                            </div>

                            <div
                                style={{
                                    ...styles.roleOption,
                                    background: roleEditModal.selectedRoles.includes('tester') ? 'rgba(142, 68, 173, 0.1)' : 'transparent',
                                    borderColor: roleEditModal.selectedRoles.includes('tester') ? '#8e44ad' : 'var(--admin-border)'
                                }}
                                onClick={() => handleToggleRole('tester')}
                            >
                                <input
                                    type="checkbox"
                                    checked={roleEditModal.selectedRoles.includes('tester')}
                                    readOnly
                                    style={styles.roleCheckbox}
                                />
                                <div>
                                    <div style={{ fontWeight: 'bold' }}>🛠 개발자 (Tester)</div>
                                    <div style={{ fontSize: '0.8em', color: 'var(--admin-text-sub)' }}>
                                        이 계정의 대여·검색 활동은 통계 집계에서 제외됩니다
                                    </div>
                                </div>
                            </div>

                            {/* [NEW] 가입 학기 수정 섹션 */}
                            <div style={{ marginBottom: '20px', padding: '15px', background: 'var(--admin-bg)', borderRadius: '8px' }}>
                                <div style={{ fontWeight: 'bold', marginBottom: '10px', fontSize: '0.95em' }}>📅 가입 학기 수정</div>
                                <div style={{ display: 'flex', gap: '10px', flexWrap: 'wrap' }}>
                                    <input
                                        type="text"
                                        autoComplete="off"
                                        placeholder={`YYYY-S (예: ${DEFAULT_SEMESTER})`}
                                        value={roleEditModal.tempSemester}
                                        onChange={(e) => setRoleEditModal(prev => ({ ...prev, tempSemester: e.target.value }))}
                                        style={{ flex: '1 1 140px', minWidth: 0, padding: '8px', borderRadius: '4px', border: '1px solid #ddd' }}
                                    />
                                    <button
                                        onClick={async () => {
                                            const val = roleEditModal.tempSemester;
                                            if (!val) return;
                                            try {
                                                await updateUserProfile(roleEditModal.member.id, { joined_semester: val });
                                                showToast('가입 학기가 수정되었습니다.', { type: 'success' });
                                                // [CRITICAL] 모달 내 member 데이터도 최신화하여 '저장' 시 권한 유실 방지
                                                setRoleEditModal(prev => ({
                                                    ...prev,
                                                    member: { ...prev.member, joined_semester: val }
                                                }));
                                                refreshMembers(); // 리스트 갱신
                                            } catch (e) {
                                                console.error('[MembersTab] 가입학기 수정 실패:', e);
                                                showToast('수정 실패: ' + e.message, { type: 'error' });
                                            }
                                        }}
                                        style={{ ...styles.paymentBtn, background: '#3498db' }}
                                    >
                                        변경
                                    </button>
                                </div>
                            </div>

                            {/* [NEW] 전화번호 수정 섹션 */}
                            <div style={{ marginBottom: '20px', padding: '15px', background: 'var(--admin-bg)', borderRadius: '8px' }}>
                                <div style={{ fontWeight: 'bold', marginBottom: '10px', fontSize: '0.95em' }}>📞 전화번호 수정</div>
                                <div style={{ display: 'flex', gap: '10px', flexWrap: 'wrap' }}>
                                    <input
                                        type="tel"
                                        inputMode="tel"
                                        autoComplete="off"
                                        placeholder="010-XXXX-XXXX"
                                        value={roleEditModal.tempPhone}
                                        onChange={(e) => setRoleEditModal(prev => ({ ...prev, tempPhone: e.target.value }))}
                                        style={{ flex: '1 1 140px', minWidth: 0, padding: '8px', borderRadius: '4px', border: '1px solid #ddd' }}
                                    />
                                    <button
                                        onClick={async () => {
                                            const val = roleEditModal.tempPhone;
                                            try {
                                                await updateUserProfile(roleEditModal.member.id, { phone: val });
                                                showToast('전화번호가 수정되었습니다.', { type: 'success' });
                                                // [CRITICAL] 모달 내 member 데이터도 최신화
                                                setRoleEditModal(prev => ({
                                                    ...prev,
                                                    member: { ...prev.member, phone: val }
                                                }));
                                                refreshMembers(); // 리스트 갱신
                                            } catch (e) {
                                                console.error('[MembersTab] 전화번호 수정 실패:', e);
                                                showToast('수정 실패: ' + e.message, { type: 'error' });
                                            }
                                        }}
                                        style={{ ...styles.paymentBtn, background: '#3498db' }}
                                    >
                                        변경
                                    </button>
                                </div>
                            </div>

                            <div style={styles.modalActions}>
                                <button
                                    onClick={handleCloseRoleEdit}
                                    style={styles.cancelBtn}
                                    onMouseEnter={(e) => {
                                        e.target.style.transform = 'translateY(-1px)';
                                        e.target.style.backgroundColor = 'rgba(108, 117, 125, 1)';
                                    }}
                                    onMouseLeave={(e) => {
                                        e.target.style.transform = 'translateY(0)';
                                        e.target.style.backgroundColor = 'rgba(108, 117, 125, 0.9)';
                                    }}
                                >
                                    ✕ 취소
                                </button>
                                <button
                                    onClick={handleSaveRoles}
                                    style={styles.saveBtn}
                                    onMouseEnter={(e) => {
                                        e.target.style.transform = 'translateY(-1px)';
                                        e.target.style.boxShadow = '0 4px 12px rgba(0, 0, 0, 0.25)';
                                        e.target.style.backgroundColor = 'rgba(52, 152, 219, 1)';
                                    }}
                                    onMouseLeave={(e) => {
                                        e.target.style.transform = 'translateY(0)';
                                        e.target.style.boxShadow = '0 2px 8px rgba(0, 0, 0, 0.15)';
                                        e.target.style.backgroundColor = 'rgba(52, 152, 219, 0.95)';
                                    }}
                                >
                                    ✓ 저장
                                </button>
                            </div>
                        </div>
                    </div>
                </div>
            )}
        </div>
    );
}

const styles = {
    refreshBtn: {
        padding: '8px 16px',
        background: 'var(--admin-card-bg)',
        color: 'var(--admin-text-main)',
        border: '1px solid var(--admin-border)',
        borderRadius: '6px',
        cursor: 'pointer',
        fontWeight: 'bold'
    },
    filterBar: {
        display: 'flex',
        gap: '15px',
        marginBottom: '20px',
        padding: '15px',
        background: 'var(--admin-card-bg)',
        borderRadius: '8px',
        border: '1px solid var(--admin-border)',
        flexWrap: 'wrap'
    },
    tabBar: {
        display: 'flex',
        gap: '8px',
        marginBottom: '15px',
        flexWrap: 'wrap'
    },
    tabBtn: {
        display: 'inline-flex',
        alignItems: 'center',
        gap: '8px',
        padding: '8px 14px',
        borderRadius: '999px',
        cursor: 'pointer',
        fontWeight: 'bold',
        fontSize: '0.9em',
        transition: 'all 0.15s'
    },
    tabCount: {
        padding: '2px 8px',
        borderRadius: '999px',
        fontSize: '0.8em',
        fontWeight: 'bold',
        minWidth: '20px',
        textAlign: 'center'
    },
    sortBtn: {
        padding: '8px 12px',
        background: 'var(--admin-primary)',
        color: '#121212',
        border: 'none',
        borderRadius: '6px',
        cursor: 'pointer',
        fontWeight: 'bold'
    },
    paymentBtn: {
        padding: '8px 12px',
        color: 'white',
        border: 'none',
        borderRadius: '6px',
        cursor: 'pointer',
        fontWeight: 'bold',
        fontSize: '0.9em'
    },
    resetBtn: {
        padding: '8px 12px',
        background: '#9b59b6',
        color: 'white',
        border: 'none',
        borderRadius: '6px',
        cursor: 'pointer',
        fontWeight: 'bold',
        fontSize: '0.9em'
    },
    infoBox: {
        marginTop: '30px',
        padding: '20px',
        background: 'rgba(187, 134, 252, 0.1)',
        border: '1px solid var(--admin-primary)',
        borderRadius: '8px',
        color: 'var(--admin-text-main)',
        fontSize: '0.9em'
    },
    roleEditBtn: {
        background: 'none',
        border: 'none',
        cursor: 'pointer',
        fontSize: '1em',
        padding: '2px 5px'
    },
    modalOverlay: {
        position: 'fixed',
        top: 0,
        left: 0,
        right: 0,
        bottom: 0,
        backgroundColor: 'rgba(0, 0, 0, 0.7)',
        display: 'flex',
        justifyContent: 'center',
        alignItems: 'center',
        zIndex: 1000
    },
    modalContent: {
        backgroundColor: 'var(--admin-card-bg)',
        padding: '24px',
        borderRadius: '12px',
        width: '90%',
        maxWidth: '400px',
        maxHeight: '85vh',
        overflowY: 'auto',
        boxSizing: 'border-box',
        border: '1px solid var(--admin-border)',
        boxShadow: '0 4px 6px rgba(0,0,0,0.3)'
    },
    roleOption: {
        display: 'flex',
        alignItems: 'center',
        padding: '12px',
        margin: '8px 0',
        borderRadius: '8px',
        border: '1px solid var(--admin-border)',
        cursor: 'pointer',
        transition: 'background 0.2s'
    },
    roleCheckbox: {
        marginRight: '12px',
        transform: 'scale(1.2)'
    },
    tempPassword: {
        fontFamily: 'ui-monospace, Menlo, Consolas, monospace',
        fontSize: '1.5em',
        letterSpacing: '0.12em',
        textAlign: 'center',
        padding: '12px',
        borderRadius: '8px',
        border: '1px solid var(--admin-border)',
        background: 'var(--admin-bg)',
        color: 'var(--admin-text-main)',
        userSelect: 'all',
        wordBreak: 'break-all'
    },
    modalActions: {
        display: 'flex',
        justifyContent: 'flex-end',
        flexWrap: 'wrap',
        gap: '10px',
        marginTop: '25px'
    },
    saveBtn: {
        padding: '10px 20px',
        background: 'rgba(52, 152, 219, 0.95)',
        color: 'white',
        border: '1px solid rgba(255, 255, 255, 0.2)',
        borderRadius: '8px',
        fontWeight: 'bold',
        cursor: 'pointer',
        transition: 'all 0.3s cubic-bezier(0.4, 0, 0.2, 1)',
        boxShadow: '0 2px 8px rgba(0, 0, 0, 0.15)'
    },
    cancelBtn: {
        padding: '10px 20px',
        background: 'rgba(108, 117, 125, 0.9)',
        color: 'white',
        border: '1px solid rgba(255, 255, 255, 0.2)',
        borderRadius: '8px',
        fontWeight: 'bold',
        cursor: 'pointer',
        transition: 'all 0.3s cubic-bezier(0.4, 0, 0.2, 1)'
    },
    editBtn: {
        padding: '8px 12px',
        background: '#3498db',
        color: 'white',
        border: 'none',
        borderRadius: '6px',
        cursor: 'pointer',
        fontWeight: 'bold',
        fontSize: '0.9em'
    }
};

export default MembersTab;

