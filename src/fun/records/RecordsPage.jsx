// 놀이터 「전략게임 평가실」 (/play/records, 2026-11-30) — spec_fun_records.md
// BGG 웨이트 상위 50 전략게임 + 해본 회원의 6축 평가(1~5, 모름 허용).
// 목록은 사진 + 6축 평균만. 행을 누르면 조회·평가 모달(RatingModal).
// 대상·순위는 fun_rating_board RPC 가 매번 계산한다(명예 포함·제외는 관리자 게임 폼에서).
import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { useLocation, useNavigate } from 'react-router-dom';
import { useAuth } from '../../contexts/AuthContext';
import { useGameData } from '../../contexts/GameDataContext';
import { fetchMyRatings, fetchRatingBoard } from '../../api_fun';
import { AXES, formatAvg } from './axes';
import RatingModal from './RatingModal';
import '../fun.css';
import './records.css';

const PAGE_SIZE = 10;

const SORTS = [{ key: 'weight', label: '웨이트 순' }, ...AXES.map((a) => ({ key: a.key, label: `${a.name} 순` }))];

const sortGames = (games, key) => {
    if (key === 'weight') return games;
    return [...games].sort((a, b) => {
        const x = a.avg?.[key];
        const y = b.avg?.[key];
        if (x == null && y == null) return a.rank - b.rank;
        if (x == null) return 1;
        if (y == null) return -1;
        return y - x || a.rank - b.rank;
    });
};

function ScoreGrid({ game }) {
    return (
        <span className="rc-grid">
            {AXES.map((a) => (
                <span key={a.key} className={`rc-cell${game.avg?.[a.key] == null ? ' is-empty' : ''}`}>
                    <span className="rc-cell-value">{formatAvg(game.avg?.[a.key])}</span>
                    <span className="rc-cell-label">{a.short}</span>
                </span>
            ))}
        </span>
    );
}

export default function RecordsPage() {
    const navigate = useNavigate();
    const location = useLocation();
    const { user, loading: authLoading } = useAuth();
    const { games: allGames } = useGameData();
    const imageById = useMemo(() => new Map((allGames || []).map((g) => [g.id, g.image])), [allGames]);
    const [board, setBoard] = useState(null);
    const [mine, setMine] = useState({});
    const [error, setError] = useState(false);
    const [sortKey, setSortKey] = useState('weight');
    const [openId, setOpenId] = useState(null);
    const [page, setPage] = useState(0);
    const listRef = useRef(null);

    const loadBoard = useCallback(async () => {
        setError(false);
        try {
            setBoard(await fetchRatingBoard());
        } catch (e) {
            console.error(e);
            setError(true);
        }
    }, []);

    useEffect(() => { loadBoard(); }, [loadBoard]);

    useEffect(() => {
        if (authLoading) return;
        if (!user) { setMine({}); return; }
        fetchMyRatings().then((m) => setMine(m || {})).catch((e) => console.error(e));
    }, [user, authLoading]);

    const games = useMemo(() => sortGames(board?.games || [], sortKey), [board, sortKey]);
    const pageCount = Math.max(1, Math.ceil(games.length / PAGE_SIZE));
    const safePage = Math.min(page, pageCount - 1);
    const pageGames = games.slice(safePage * PAGE_SIZE, (safePage + 1) * PAGE_SIZE);
    const minCount = board?.min_count ?? 3;

    const goPage = (n) => {
        setPage(n);
        listRef.current?.scrollIntoView({ block: 'start' });
    };
    const openGame = openId == null ? null : (board?.games || []).find((g) => g.id === openId) || null;

    const onSaved = (gameId, row) => {
        setMine((m) => {
            const next = { ...m };
            if (row) next[gameId] = row; else delete next[gameId];
            return next;
        });
        loadBoard();
    };

    const goLogin = () => navigate('/login', { state: { from: location.pathname } });

    return (
        <div className="fun-page rc-page">
            <div className="fun-header">
                <button type="button" onClick={() => navigate('/play')} className="fun-back-btn" aria-label="놀이터로">←</button>
                <h2 className="fun-title">전략게임 평가실</h2>
            </div>
            <p className="fun-subtitle">
                TOP 50 고웨이트 전략게임과 평가{board ? ` · 평가한 회원 ${board.raters}명` : ''}
            </p>

            {error ? (
                <div className="fun-status">
                    <p>목록을 불러오지 못함</p>
                    <button type="button" onClick={loadBoard}>다시 시도</button>
                </div>
            ) : !board ? (
                <p className="fun-status">불러오는 중</p>
            ) : (
                <>
                    <div className="rc-toolbar">
                        <select className="rc-sort" aria-label="정렬" value={sortKey} onChange={(e) => { setSortKey(e.target.value); setPage(0); }}>
                            {SORTS.map((s) => <option key={s.key} value={s.key}>{s.label}</option>)}
                        </select>
                        <span className="rc-hint">눌러서 평가 · 평균은 {minCount}명부터 · 5점이 좋음</span>
                    </div>

                    <ol className="rc-list" ref={listRef} start={safePage * PAGE_SIZE + 1}>
                        {pageGames.map((g) => (
                            <li key={g.id} className="rc-item">
                                <button type="button" className="rc-row" onClick={() => setOpenId(g.id)}
                                    aria-haspopup="dialog" aria-label={`${g.rank}위 ${g.name} 평가 보기`}>
                                    <span className="rc-title">
                                        <span className="rc-rank">{g.rank}</span>
                                        <span className="rc-name">{g.name}</span>
                                        {g.honor && <span className="rc-badge rc-badge-honor">명예</span>}
                                        {!g.rentable && <span className="rc-badge">대여 불가</span>}
                                        {mine[g.id] && <span className="rc-badge rc-badge-mine">내 평가</span>}
                                    </span>
                                    <span className="rc-body">
                                        <span className="rc-thumb">
                                            {imageById.get(g.id)
                                                ? <img src={imageById.get(g.id)} alt="" loading="lazy" />
                                                : <span className="rc-thumb-fallback">{g.name.slice(0, 1)}</span>}
                                        </span>
                                        <ScoreGrid game={g} />
                                    </span>
                                    <span className="rc-meta">
                                        <span>웨이트 {Number(g.weight).toFixed(2)}</span>
                                        <span>{g.raters}명 평가</span>
                                    </span>
                                </button>
                            </li>
                        ))}
                    </ol>

                    {pageCount > 1 && (
                        <nav className="rc-pager" aria-label="페이지">
                            <button type="button" className="rc-page-btn" onClick={() => goPage(safePage - 1)}
                                disabled={safePage === 0} aria-label="이전 페이지">‹</button>
                            {Array.from({ length: pageCount }, (_, i) => (
                                <button key={i} type="button" className={`rc-page-btn${i === safePage ? ' is-on' : ''}`}
                                    onClick={() => goPage(i)} aria-current={i === safePage ? 'page' : undefined}
                                    aria-label={`${i * PAGE_SIZE + 1}~${Math.min((i + 1) * PAGE_SIZE, games.length)}위`}>
                                    {i + 1}
                                </button>
                            ))}
                            <button type="button" className="rc-page-btn" onClick={() => goPage(safePage + 1)}
                                disabled={safePage === pageCount - 1} aria-label="다음 페이지">›</button>
                        </nav>
                    )}
                    <p className="rc-page-range">{safePage * PAGE_SIZE + 1}~{Math.min((safePage + 1) * PAGE_SIZE, games.length)}위 / {games.length}</p>
                </>
            )}

            <RatingModal
                game={openGame}
                image={openGame ? imageById.get(openGame.id) : null}
                mine={openGame ? mine[openGame.id] || null : null}
                minCount={minCount}
                loggedIn={!!user}
                onLogin={goLogin}
                onClose={() => setOpenId(null)}
                onSaved={onSaved}
            />
        </div>
    );
}
