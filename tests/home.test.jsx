import React from 'react';
import { afterEach, beforeEach, expect, it, vi } from 'vitest';
import { act, cleanup, fireEvent, render, screen } from '@testing-library/react';
import { MemoryRouter } from 'react-router-dom';
import Home from '../src/pages/Home';

const { data, auth, fetchOfficeStatus, fetchOfficeHoursConfig, fetchOfficeInfo } = vi.hoisted(() => {
    const fetchOfficeStatus = vi.fn();
    const fetchOfficeHoursConfig = vi.fn();
    // 홈은 상태·설정을 한 요청으로 받는다. 테스트는 두 값을 따로 조절할 수 있게 나눠 둔다
    const fetchOfficeInfo = vi.fn(async () => ({ status: await fetchOfficeStatus(), config: await fetchOfficeHoursConfig() }));
    return { data: {}, auth: {}, fetchOfficeStatus, fetchOfficeHoursConfig, fetchOfficeInfo };
});
vi.mock('../src/contexts/GameDataContext', () => ({ useGameData: () => data }));
vi.mock('../src/contexts/AuthContext', () => ({ useAuth: () => auth }));
vi.mock('../src/api_fun', () => ({
    fetchWorldcupRanking: () => Promise.resolve({ items: [] }),
    fetchTierCommunity: () => Promise.resolve({ items: [], min_sample: 3 }),
    fetchMyTier: () => Promise.resolve(null),
    saveMyTier: () => Promise.resolve({ ok: true }),
    setTierPublic: () => Promise.resolve(true),
}));
vi.mock('../src/api', () => ({ sendLog: vi.fn(), fetchOfficeInfo, fetchPaymentCheckEnabled: vi.fn(async () => true) }));
vi.mock('../src/components/Header', () => ({ default: () => null }));
vi.mock('../src/components/InfoBar', () => ({ default: () => null }));
vi.mock('../src/components/InfoModal', () => ({ default: () => null }));
vi.mock('../src/components/PoweredByBGG', () => ({ default: () => null }));
const mount = async () => {
    let view;
    await act(async () => { view = render(<MemoryRouter><Home /></MemoryRouter>); });
    return view;
};
beforeEach(() => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date('2026-09-08T08:59:50Z'));
    Object.assign(data, { games: [], trending: [], config: null, loading: false, error: null, trendingError: null, refreshGames: vi.fn() });
    Object.assign(auth, { user: null, profile: null, roles: [], loading: false });
    fetchOfficeStatus.mockReset().mockResolvedValue({ open: true, auto_close_at: '2026-09-08T09:00:00Z' });
    fetchOfficeHoursConfig.mockReset().mockResolvedValue({ schedule_text: '평일 17~18시 운영', auto_close_hour: 18 });
});
afterEach(() => { cleanup(); vi.useRealTimers(); });

it('hides the office card at the deadline without requiring a server refresh (closed = nothing shown)', async () => {
    await mount();
    expect(screen.getByText(/18:00까지 빌릴 수 있어요/)).toBeTruthy();
    await act(async () => { vi.advanceTimersByTime(10_000); });
    expect(screen.queryByText(/18:00까지/)).toBeNull();
    expect(screen.queryByText('평일 17~18시 운영')).toBeNull();
    expect(fetchOfficeStatus).toHaveBeenCalledTimes(1);
});

it('uses Korean office time when only configured closing time is available', async () => {
    fetchOfficeStatus.mockResolvedValue({ open: true });
    await mount();
    expect(screen.getByText(/18:00까지 빌릴 수 있어요/)).toBeTruthy();
});

it('refreshes office status on poll, focus and visibility, and cleans up after unmount', async () => {
    const view = await mount();
    fetchOfficeStatus.mockResolvedValue({ open: false });
    // 폴링은 60초마다 (2026-10-08: 30초 → 60초, 숨은 탭에서는 멈춤)
    await act(async () => { vi.advanceTimersByTime(30_000); });
    expect(fetchOfficeStatus).toHaveBeenCalledTimes(1);
    await act(async () => { vi.advanceTimersByTime(30_000); });
    expect(fetchOfficeStatus).toHaveBeenCalledTimes(2);
    // 앱 전환 직후(폴링 5초 안)의 focus 는 건너뛴다
    await act(async () => { fireEvent.focus(window); });
    expect(fetchOfficeStatus).toHaveBeenCalledTimes(2);
    await act(async () => { vi.advanceTimersByTime(5_000); fireEvent.focus(window); });
    expect(fetchOfficeStatus).toHaveBeenCalledTimes(3);
    await act(async () => { vi.advanceTimersByTime(5_000); fireEvent(document, new Event('visibilitychange')); });
    expect(fetchOfficeStatus).toHaveBeenCalledTimes(4);
    view.unmount();
    await act(async () => { vi.advanceTimersByTime(60_000); fireEvent.focus(window); });
    expect(fetchOfficeStatus).toHaveBeenCalledTimes(4);
    expect(fetchOfficeInfo).toHaveBeenCalledTimes(4); // 상태·설정이 매번 한 요청
});

it('counts one app switch (focus + visibilitychange together) as one office request', async () => {
    await mount();
    await act(async () => { vi.advanceTimersByTime(10_000); });
    await act(async () => { fireEvent.focus(window); fireEvent(document, new Event('visibilitychange')); });
    expect(fetchOfficeInfo).toHaveBeenCalledTimes(2);
});

it('does not poll office status while the tab is hidden', async () => {
    await mount();
    const spy = vi.spyOn(document, 'visibilityState', 'get').mockReturnValue('hidden');
    await act(async () => { vi.advanceTimersByTime(120_000); });
    expect(fetchOfficeStatus).toHaveBeenCalledTimes(1);
    spy.mockRestore();
});

it('shows nothing when the office status fails to load, and recovers on the next poll', async () => {
    fetchOfficeStatus.mockRejectedValue(new Error('offline'));
    await mount();
    expect(screen.queryByRole('alert')).toBeNull();
    expect(screen.queryByText(/무료 대여 진행 중/)).toBeNull();
    fetchOfficeStatus.mockResolvedValue({ open: true });
    fetchOfficeHoursConfig.mockResolvedValue({});
    await act(async () => { vi.advanceTimersByTime(60_000); });
    expect(screen.getByText('무료 대여 진행 중!')).toBeTruthy();
});

it('offers native links for search, browsing, ranked games, the full ranking and the playground', async () => {
    data.trending = Array.from({ length: 6 }, (_, id) => ({ id, name: `게임 ${id}`, category: '전략' }));
    await mount();
    const search = screen.getByRole('link', { name: /어떤 게임을 찾으세요/ });
    expect(search.getAttribute('href')).toBe('/search');
    search.focus();
    expect(document.activeElement).toBe(search);
    expect(screen.getByRole('link', { name: /게임 모두 보기/ }).getAttribute('href')).toBe('/search');
    expect(screen.getByRole('link', { name: /카테고리별로/ }).getAttribute('href')).toBe('/categories');
    expect(screen.getByRole('link', { name: /게임 0/ }).getAttribute('href')).toBe('/game/0');
    expect(screen.getByRole('link', { name: '전체 순위' }).getAttribute('href')).toBe('/search?type=trending');
    // 놀이터 입구는 버튼 하나 — 누르면 아래로 펼쳐 콘텐츠 링크가 나온다
    const playToggle = screen.getByRole('button', { name: /놀이터/ });
    expect(playToggle.getAttribute('aria-expanded')).toBe('false');
    expect(screen.queryByRole('link', { name: /머더미스터리 티어표/ })).toBeNull();
    fireEvent.click(playToggle);
    expect(playToggle.getAttribute('aria-expanded')).toBe('true');
    expect(screen.getByRole('link', { name: /이상형 월드컵/ }).getAttribute('href')).toBe('/play/worldcup');
    expect(screen.getByRole('link', { name: /머더미스터리 티어표/ }).getAttribute('href')).toBe('/play/tier/murder');
    expect(screen.getByRole('link', { name: /성향검사/ }).getAttribute('href')).toBe('/play/quiz');
    fireEvent.click(playToggle);
    sessionStorage.clear();
});

it('puts event/group rental near the top only for signed-out visitors', async () => {
    const view = await mount();
    expect(screen.getByRole('link', { name: /행사·단체 대여/ }).getAttribute('href')).toBe('/org-rental');
    view.unmount();
    Object.assign(auth, { user: { id: 'u1' }, profile: { name: '부원', is_paid: true } });
    await mount();
    expect(screen.queryByRole('link', { name: /행사·단체 대여/ })).toBeNull();
    expect(screen.queryByRole('link', { name: /부원 가입 신청/ })).toBeNull();
});

it('shows admin recommendation bundles as switchable tags with a detail link', async () => {
    data.games = [
        { id: 1, name: '카탄', category: '보드게임', tags: '#팀모임' },
        { id: 2, name: '스플렌더', category: '보드게임', tags: '#룸메' },
    ];
    data.config = [
        { key: 'a', label: '🎲 팀모임 추천', value: '#팀모임' },
        { key: 'b', label: '🏠 룸메 추천', value: '#룸메' },
    ];
    await mount();
    expect(screen.getByRole('tab', { name: '#팀모임', selected: true })).toBeTruthy();
    expect(screen.getByRole('link', { name: /카탄/ })).toBeTruthy();
    expect(screen.getByRole('link', { name: /자세히 보기/ }).getAttribute('href')).toBe(`/search?query=${encodeURIComponent('#팀모임')}`);
    await act(async () => { vi.advanceTimersByTime(6_000); });
    expect(screen.getByRole('tab', { name: '#룸메', selected: true })).toBeTruthy();
    fireEvent.click(screen.getByRole('tab', { name: '#팀모임' }));
    await act(async () => { vi.advanceTimersByTime(12_000); });
    expect(screen.getByRole('tab', { name: '#팀모임', selected: true })).toBeTruthy();
});

it.each(['error', 'trendingError'])('shows %s with retry instead of zero-game rankings', async key => {
    data[key] = new Error('offline');
    await mount();
    expect(screen.getByRole('alert')).toBeTruthy();
    expect(screen.queryByText('최근 7일간 집계된 인기 게임이 없습니다.')).toBeNull();
    fireEvent.click(screen.getByRole('button', { name: '게임 목록 다시 시도' }));
    expect(data.refreshGames).toHaveBeenCalledTimes(1);
});

it('explains an empty successful ranking', async () => {
    await mount();
    expect(screen.getByText('최근 7일간 집계된 인기 게임이 없습니다.')).toBeTruthy();
});

// ── 메인 구성 A안 (2026-10-12) ─────────────────────────────────────────
const NOW = new Date('2026-09-08T08:59:50Z'); // beforeEach 의 시스템 시각
const at = (ms) => new Date(NOW.getTime() + ms).toISOString();
const paid = () => Object.assign(auth, { user: { id: 'me' }, profile: { name: '부원', is_paid: true }, roles: [] });

it('orders the page: my rentals → search → situation picks → trending → playground', async () => {
    paid();
    data.config = [{ key: 'a', label: '가볍게', value: '#가볍게' }];
    data.games = [{ id: 1, name: '보난자', category: '전략', tags: '#가볍게', rentals: [{ rental_id: 'r1', type: 'RENT', user_id: 'me', due_date: at(86400000) }] }];
    data.trending = [{ id: 1, name: '보난자', category: '전략' }];
    const { container } = await mount();
    const html = container.innerHTML;
    const pos = (needle) => html.indexOf(needle);
    expect(pos('내 대여')).toBeGreaterThan(-1);
    expect(pos('내 대여')).toBeLessThan(pos('어떤 게임을 찾으세요'));
    expect(pos('어떤 게임을 찾으세요')).toBeLessThan(pos('#가볍게'));
    expect(pos('#가볍게')).toBeLessThan(pos('요즘 뜨는 게임'));
    expect(pos('요즘 뜨는 게임')).toBeLessThan(pos('home-play-toggle'));
});

it('my rentals card counts only my own rows, shows the nearest due day and the pickup deadline, and links to my page', async () => {
    paid();
    data.games = [
        { id: 1, name: 'A', rentals: [{ rental_id: 'r1', type: 'RENT', user_id: 'me', due_date: at(3 * 86400000) }] },
        { id: 2, name: 'B', rentals: [{ rental_id: 'r2', type: 'DIBS', user_id: 'me', due_date: at(80 * 60000) }] },
        // 관리자 화면에선 남의 행에도 user_id 가 채워진다 — 세면 안 된다
        { id: 3, name: 'C', rentals: [{ rental_id: 'r3', type: 'RENT', user_id: 'other', due_date: at(-86400000) }] },
    ];
    await mount();
    const card = screen.getByRole('link', { name: /내 대여/ });
    expect(card.getAttribute('href')).toBe('/mypage');
    expect(card.textContent).toMatch(/대여 중 1/);
    expect(card.textContent).toMatch(/반납까지 D-3/);
    expect(card.textContent).toMatch(/찜 1/);
    expect(card.textContent).toMatch(/수령 마감 1시간 20분 전/);
    expect(card.className).not.toMatch(/is-overdue/);
});

it('my rentals card highlights an overdue rental', async () => {
    paid();
    data.games = [{ id: 1, name: 'A', rentals: [{ rental_id: 'r1', type: 'RENT', user_id: 'me', due_date: at(-2 * 86400000) }] }];
    await mount();
    const card = screen.getByRole('link', { name: /내 대여/ });
    expect(card.className).toMatch(/is-overdue/);
    expect(card.textContent).toMatch(/연체 \d+일/);
});

it('with nothing rented or reserved, nothing sits above the search box', async () => {
    paid();
    data.games = [{ id: 1, name: 'A', rentals: [] }];
    const { container } = await mount();
    expect(screen.queryByRole('link', { name: /내 대여/ })).toBeNull();
    expect(screen.queryByRole('link', { name: /대여 기록·찜 목록/ })).toBeNull();
    expect(container.querySelector('.home-my-card')).toBeNull();
});

it('a signed-in member who has not paid dues still sees the event rental / join pair instead', async () => {
    Object.assign(auth, { user: { id: 'me' }, profile: { name: '신입', is_paid: false }, roles: [] });
    data.games = [{ id: 1, name: 'A', rentals: [{ rental_id: 'r1', type: 'RENT', user_id: 'me', due_date: at(86400000) }] }];
    await mount();
    expect(screen.getByRole('link', { name: /행사·단체 대여/ })).toBeTruthy();
    expect(screen.queryByRole('link', { name: /내 대여/ })).toBeNull();
    expect(screen.queryByRole('link', { name: /대여 기록·찜 목록/ })).toBeNull();
});
