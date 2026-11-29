// src/admin/StatsTab.jsx
// 설명: 관리자 통계 탭 — 대여 현황, 인기 게임, 채널별 비율, 인기 검색어

import { useState, useEffect, useRef } from 'react';
import {
  BarChart, Bar, XAxis, YAxis, CartesianGrid, Tooltip, Legend, ResponsiveContainer,
  PieChart, Pie, Cell
} from 'recharts';
import { supabase } from '../lib/supabaseClient.jsx';
import AdminAnalytics from './AdminAnalytics.jsx';
import WorldcupStatsPanel from './WorldcupStatsPanel.jsx';
import QuizStatsPanel from './QuizStatsPanel.jsx';
import TierStatsPanel from './TierStatsPanel.jsx';
import ExternalRentalStatsPanel from './ExternalRentalStatsPanel.jsx';

const CARD_STYLE = {
  background: 'var(--admin-card-bg)',
  border: '1px solid var(--admin-border)',
  borderRadius: '8px',
  padding: '20px',
};

const TOOLTIP_STYLE = {
  contentStyle: {
    background: 'var(--admin-card-bg)',
    border: '1px solid var(--admin-border)',
    color: 'var(--admin-text-main)',
  },
};

const SOURCE_LABELS = {
  kiosk: '키오스크',
  app: '앱(찜)',
  admin: '관리자',
};

const SOURCE_COLORS = {
  kiosk: '#667eea',
  app: '#48bb78',
  admin: '#ed8936',
};

function formatDate(dateStr) {
  const d = new Date(dateStr);
  const mm = String(d.getMonth() + 1).padStart(2, '0');
  const dd = String(d.getDate()).padStart(2, '0');
  return `${mm}/${dd}`;
}

// 좁은 화면(폰) 여부 — 차트 축 폭·라벨을 줄이는 데 쓴다
function useIsNarrow(query = '(max-width: 600px)') {
  const [narrow, setNarrow] = useState(
    () => typeof window !== 'undefined' && window.matchMedia(query).matches
  );
  useEffect(() => {
    const mq = window.matchMedia(query);
    const handler = (e) => setNarrow(e.matches);
    mq.addEventListener('change', handler);
    return () => mq.removeEventListener('change', handler);
  }, [query]);
  return narrow;
}

// 긴 게임명은 폰에서 축 라벨이 차트를 다 먹으므로 말줄임
function truncateLabel(value, max) {
  const s = String(value ?? '');
  return s.length > max ? `${s.slice(0, max)}…` : s;
}

export default function StatsTab() {
  const [period, setPeriod] = useState(30);
  const [showWorldcup, setShowWorldcup] = useState(false);
  const [showQuiz, setShowQuiz] = useState(false);
  const [showTier, setShowTier] = useState(false);
  const [rentalStats, setRentalStats] = useState([]);
  const [topGames, setTopGames] = useState([]);
  const [overdueStats, setOverdueStats] = useState(null);
  const [sourceBreakdown, setSourceBreakdown] = useState([]);
  const [popularSearches, setPopularSearches] = useState([]);
  const [loading, setLoading] = useState(false);
  const isNarrow = useIsNarrow();
  // 기간 버튼 연타 시 늦게 도착한 이전 요청이 최신 데이터를 덮어쓰지 않도록
  const requestIdRef = useRef(0);

  // 한 번만 로드되는 집계 카드 데이터
  const [currentlyRented, setCurrentlyRented] = useState(null);
  const [totalGames, setTotalGames] = useState(null);

  // 단독 쿼리 (period 무관)
  useEffect(() => {
    async function loadStaticStats() {
      try {
        const [rentedRes, gamesRes] = await Promise.all([
          supabase
            .from('rentals')
            .select('rental_id', { count: 'exact' })
            .eq('type', 'RENT')
            .is('returned_at', null),
          // 떠난 게임(retired_at)은 보유 게임 수에서 뺀다 (행은 남아 있다)
          supabase.from('games').select('id', { count: 'exact' }).is('retired_at', null),
        ]);
        if (rentedRes.error) console.error('rentals count error:', rentedRes.error);
        else setCurrentlyRented(rentedRes.count ?? 0);
        if (gamesRes.error) console.error('games count error:', gamesRes.error);
        else setTotalGames(gamesRes.count ?? 0);
      } catch (e) {
        console.error('loadStaticStats error:', e);
      }
    }
    loadStaticStats();
  }, []);

  // period 변경 시 RPC 동시 호출
  useEffect(() => {
    async function loadStats() {
      const requestId = ++requestIdRef.current;
      setLoading(true);
      try {
        const [
          rentalStatsRes,
          topGamesRes,
          overdueStatsRes,
          sourceBreakdownRes,
          popularSearchesRes,
        ] = await Promise.all([
          supabase.rpc('get_rental_stats', { p_days: period }),
          supabase.rpc('get_top_rented_games', { p_limit: 10, p_days: period }),
          supabase.rpc('get_overdue_stats', { p_days: period }),
          supabase.rpc('get_rental_source_breakdown', { p_days: period }),
          supabase.rpc('get_popular_searches', { p_limit: 20, p_days: period }),
        ]);

        // 이미 다른 기간으로 바뀌었으면 이 응답은 버린다
        if (requestId !== requestIdRef.current) return;

        if (rentalStatsRes.error) console.error('get_rental_stats error:', rentalStatsRes.error);
        else setRentalStats(rentalStatsRes.data ?? []);

        if (topGamesRes.error) console.error('get_top_rented_games error:', topGamesRes.error);
        else setTopGames(topGamesRes.data ?? []);

        if (overdueStatsRes.error) console.error('get_overdue_stats error:', overdueStatsRes.error);
        else setOverdueStats(overdueStatsRes.data?.[0] ?? null);

        if (sourceBreakdownRes.error) console.error('get_rental_source_breakdown error:', sourceBreakdownRes.error);
        else setSourceBreakdown(sourceBreakdownRes.data ?? []);

        if (popularSearchesRes.error) console.error('get_popular_searches error:', popularSearchesRes.error);
        else setPopularSearches(popularSearchesRes.data ?? []);
      } catch (e) {
        console.error('StatsTab loadStats error:', e);
      } finally {
        if (requestId === requestIdRef.current) setLoading(false);
      }
    }

    loadStats();
  }, [period]);

  const totalRentCount = rentalStats.reduce((sum, row) => sum + (row.rent_count ?? 0), 0);

  const rentalChartData = rentalStats.map((row) => ({
    ...row,
    date: formatDate(row.date),
  }));

  const pieData = sourceBreakdown.map((row) => ({
    name: SOURCE_LABELS[row.source] ?? row.source,
    value: row.count ?? 0,
    source: row.source,
  }));

  return (
    <div style={{ color: 'var(--admin-text-main)', padding: '16px', display: 'flex', flexDirection: 'column', gap: '24px' }}>

      {/* 안내: 개발자(tester) role 보유자의 활동은 모든 집계에서 제외됨 */}
      <div style={{
        fontSize: '0.8rem',
        color: 'var(--admin-text-sub)',
        background: 'rgba(142, 68, 173, 0.08)',
        border: '1px solid var(--admin-border)',
        borderRadius: '6px',
        padding: '8px 12px',
      }}>
        🛠 <b>개발자(tester) role</b> 보유 계정의 대여·검색 활동은 모든 집계에서 제외됩니다.
      </div>

      {/* 이상형 월드컵 통계: 버튼으로 펼쳐서 조회 */}
      <div>
        <button
          type="button"
          onClick={() => setShowWorldcup((v) => !v)}
          aria-expanded={showWorldcup}
          style={{
            padding: '10px 18px', borderRadius: '8px', border: '1px solid var(--admin-border)', cursor: 'pointer',
            background: showWorldcup ? '#667eea' : 'var(--admin-card-bg)', color: showWorldcup ? '#fff' : 'var(--admin-text-main)',
            fontWeight: 'bold',
          }}
        >
          🏆 이상형 월드컵 통계 {showWorldcup ? '접기' : '보기'}
        </button>
        {showWorldcup && <div style={{ marginTop: '16px' }}><WorldcupStatsPanel /></div>}
      </div>

      {/* 보드게임 성향검사 통계: 버튼으로 펼쳐서 조회 (운영진만, 집계만) */}
      <div>
        <button
          type="button"
          onClick={() => setShowQuiz((v) => !v)}
          aria-expanded={showQuiz}
          style={{
            padding: '10px 18px', borderRadius: '8px', border: '1px solid var(--admin-border)', cursor: 'pointer',
            background: showQuiz ? '#667eea' : 'var(--admin-card-bg)', color: showQuiz ? '#fff' : 'var(--admin-text-main)',
            fontWeight: 'bold',
          }}
        >
          🧭 성향검사 통계 {showQuiz ? '접기' : '보기'}
        </button>
        {showQuiz && <div style={{ marginTop: '16px' }}><QuizStatsPanel /></div>}
      </div>

      {/* 머더미스터리 티어표 통계: 버튼으로 펼쳐서 조회 (집계만) */}
      <div>
        <button
          type="button"
          onClick={() => setShowTier((v) => !v)}
          aria-expanded={showTier}
          style={{
            padding: '10px 18px', borderRadius: '8px', border: '1px solid var(--admin-border)', cursor: 'pointer',
            background: showTier ? '#667eea' : 'var(--admin-card-bg)', color: showTier ? '#fff' : 'var(--admin-text-main)',
            fontWeight: 'bold',
          }}
        >
          🔪 머더 티어표 통계 {showTier ? '접기' : '보기'}
        </button>
        {showTier && <div style={{ marginTop: '16px' }}><TierStatsPanel /></div>}
      </div>

      <AdminAnalytics />

      {/* 기존 운영 요약 */}
      <div style={{ borderTop: '1px solid var(--admin-border)', paddingTop: '24px' }}>
        <h3 style={{ margin: '0 0 -8px', color: 'var(--admin-text-main)' }}>운영 요약</h3>

      {/* 1. 기간 선택 버튼 */}
      <div style={{ display: 'flex', gap: '8px', flexWrap: 'wrap' }}>
        {[7, 30, 90].map((p) => (
          <button
            key={p}
            onClick={() => setPeriod(p)}
            style={{
              padding: '8px 18px',
              borderRadius: '6px',
              border: '1px solid var(--admin-border)',
              background: period === p ? '#667eea' : 'var(--admin-card-bg)',
              color: period === p ? '#fff' : 'var(--admin-text-main)',
              cursor: 'pointer',
              fontWeight: period === p ? 'bold' : 'normal',
              transition: 'background 0.2s',
            }}
          >
            {p}일
          </button>
        ))}
      </div>

      {/* 2. 요약 카드 4개 */}
      <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(160px, 1fr))', gap: '16px' }}>
        {[
          { label: '총 대여 건수', value: loading ? '...' : totalRentCount },
          { label: '현재 대여 중', value: currentlyRented === null ? '...' : currentlyRented },
          { label: '연체율', value: loading ? '...' : `${overdueStats?.overdue_rate ?? 0}%` },
          { label: '총 게임 수', value: totalGames === null ? '...' : totalGames },
        ].map(({ label, value }) => (
          <div key={label} style={{ ...CARD_STYLE, textAlign: 'center' }}>
            <div style={{ color: 'var(--admin-text-sub)', fontSize: '0.85rem', marginBottom: '8px' }}>{label}</div>
            <div style={{ fontSize: '1.8rem', fontWeight: 'bold', color: 'var(--admin-text-main)' }}>{value}</div>
          </div>
        ))}
      </div>

      <div style={{ opacity: loading ? 0.4 : 1, pointerEvents: loading ? 'none' : 'auto', transition: 'opacity 0.2s' }}>
        {/* 3. 대여량 추이 BarChart */}
        <div style={{ ...CARD_STYLE, marginBottom: '24px' }}>
          <h3 style={{ color: 'var(--admin-text-main)', marginTop: 0, marginBottom: '16px' }}>대여량 추이 (최근 {period}일)</h3>
          {rentalChartData.length === 0 ? (
            <div style={{ color: 'var(--admin-text-sub)', textAlign: 'center', padding: '40px' }}>데이터가 없습니다.</div>
          ) : (
            <ResponsiveContainer width="100%" height={260}>
              <BarChart data={rentalChartData} margin={{ top: 5, right: 20, left: 0, bottom: 5 }}>
                <CartesianGrid strokeDasharray="3 3" stroke="var(--admin-border)" />
                <XAxis dataKey="date" stroke="#a0a0a0" tick={{ fill: '#a0a0a0', fontSize: 12 }} />
                <YAxis stroke="#a0a0a0" tick={{ fill: '#a0a0a0', fontSize: 12 }} />
                <Tooltip {...TOOLTIP_STYLE} />
                <Legend wrapperStyle={{ color: 'var(--admin-text-main)' }} />
                <Bar dataKey="rent_count" name="대여" fill="#667eea" />
                <Bar dataKey="return_count" name="반납" fill="#48bb78" />
              </BarChart>
            </ResponsiveContainer>
          )}
        </div>

        {/* 4. 인기 게임 TOP 10 가로 BarChart */}
        <div style={{ ...CARD_STYLE, marginBottom: '24px' }}>
          <h3 style={{ color: 'var(--admin-text-main)', marginTop: 0, marginBottom: '16px' }}>인기 게임 TOP 10</h3>
          {topGames.length === 0 ? (
            <div style={{ color: 'var(--admin-text-sub)', textAlign: 'center', padding: '40px' }}>데이터가 없습니다.</div>
          ) : (
            <ResponsiveContainer width="100%" height={topGames.length * 40 + 40}>
              <BarChart
                layout="vertical"
                data={topGames}
                margin={{ top: 5, right: isNarrow ? 12 : 30, left: isNarrow ? 0 : 10, bottom: 5 }}
              >
                <CartesianGrid strokeDasharray="3 3" stroke="var(--admin-border)" />
                <XAxis type="number" stroke="#a0a0a0" tick={{ fill: '#a0a0a0', fontSize: 12 }} />
                <YAxis
                  type="category"
                  dataKey="game_name"
                  width={isNarrow ? 90 : 140}
                  stroke="#a0a0a0"
                  tick={{ fill: '#a0a0a0', fontSize: isNarrow ? 11 : 12 }}
                  tickFormatter={(v) => (isNarrow ? truncateLabel(v, 8) : v)}
                />
                <Tooltip
                  {...TOOLTIP_STYLE}
                  formatter={(value, name, props) => {
                    const avg = props?.payload?.avg_duration_hours;
                    return [
                      `${value}건${avg != null ? ` (평균 ${Math.round(avg)}시간)` : ''}`,
                      '대여 횟수',
                    ];
                  }}
                />
                <Bar dataKey="rent_count" name="대여 횟수" fill="#ed8936" />
              </BarChart>
            </ResponsiveContainer>
          )}
        </div>

        {/* 5. 채널별 대여 비율 PieChart */}
        <div style={{ ...CARD_STYLE, marginBottom: '24px' }}>
          <h3 style={{ color: 'var(--admin-text-main)', marginTop: 0, marginBottom: '16px' }}>채널별 대여 비율</h3>
          {pieData.length === 0 ? (
            <div style={{ color: 'var(--admin-text-sub)', textAlign: 'center', padding: '40px' }}>데이터 수집 중</div>
          ) : (
            <div style={{ display: 'flex', alignItems: 'center', gap: '32px', flexWrap: 'wrap' }}>
              {/* 고정 220px 대신 부모 폭 기준 — 폰에서는 라벨이 잘리므로 퍼센트만 표시하고 이름은 범례로 */}
              <div style={{ flex: '0 1 260px', minWidth: 200, maxWidth: 260 }}>
              <ResponsiveContainer width="100%" height={220}>
                <PieChart>
                  <Pie
                    data={pieData}
                    cx="50%"
                    cy="50%"
                    outerRadius={isNarrow ? 70 : 90}
                    dataKey="value"
                    nameKey="name"
                    label={({ name, percent }) => (
                      isNarrow ? `${(percent * 100).toFixed(0)}%` : `${name} ${(percent * 100).toFixed(0)}%`
                    )}
                    labelLine={{ stroke: '#a0a0a0' }}
                  >
                    {pieData.map((entry, index) => (
                      <Cell
                        key={`cell-${index}`}
                        fill={SOURCE_COLORS[entry.source] ?? '#718096'}
                      />
                    ))}
                  </Pie>
                  <Tooltip {...TOOLTIP_STYLE} />
                </PieChart>
              </ResponsiveContainer>
              </div>
              {/* 범례 */}
              <div style={{ display: 'flex', flexDirection: 'column', gap: '10px' }}>
                {pieData.map((entry) => (
                  <div key={entry.source} style={{ display: 'flex', alignItems: 'center', gap: '8px' }}>
                    <div style={{ width: '14px', height: '14px', borderRadius: '3px', background: SOURCE_COLORS[entry.source] ?? '#718096' }} />
                    <span style={{ color: 'var(--admin-text-main)', fontSize: '0.9rem' }}>
                      {entry.name}: {entry.value}건
                    </span>
                  </div>
                ))}
              </div>
            </div>
          )}
        </div>

        {/* 6. 인기 검색어 TOP 20 */}
        <div style={CARD_STYLE}>
          <h3 style={{ color: 'var(--admin-text-main)', marginTop: 0, marginBottom: '16px' }}>인기 검색어 TOP 20</h3>
          {popularSearches.length === 0 ? (
            <div style={{ color: 'var(--admin-text-sub)', textAlign: 'center', padding: '40px' }}>아직 검색 로그가 없습니다.</div>
          ) : (
            <div className="admin-table-wrap">
            <table style={{ width: '100%', borderCollapse: 'collapse', fontSize: '0.9rem' }}>
              <thead>
                <tr style={{ borderBottom: '1px solid var(--admin-border)' }}>
                  {['순위', '검색어', '검색 횟수'].map((h) => (
                    <th
                      key={h}
                      style={{
                        textAlign: h === '순위' ? 'center' : 'left',
                        padding: '8px 12px',
                        color: 'var(--admin-text-sub)',
                        fontWeight: 'normal',
                      }}
                    >
                      {h}
                    </th>
                  ))}
                </tr>
              </thead>
              <tbody>
                {popularSearches.map((row, idx) => (
                  <tr
                    key={idx}
                    style={{ borderBottom: '1px solid var(--admin-border)' }}
                  >
                    <td style={{ textAlign: 'center', padding: '8px 12px', color: 'var(--admin-text-sub)' }}>{idx + 1}</td>
                    <td style={{ padding: '8px 12px', color: 'var(--admin-text-main)' }}>{row.query ?? '-'}</td>
                    <td style={{ padding: '8px 12px', color: 'var(--admin-text-main)' }}>{row.search_count ?? 0}</td>
                  </tr>
                ))}
              </tbody>
            </table>
            </div>
          )}
        </div>
      </div>
      </div>

      {/* 외부 대여(행사·단체) — 회원 통계와 섞지 않고 따로. 기간은 위 기간 버튼과 같다 */}
      <div style={{ marginTop: '20px' }}>
        <ExternalRentalStatsPanel period={period} />
      </div>
    </div>
  );
}
