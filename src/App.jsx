// src/App.js
// 최종 수정일: 2026.02.19 (구조 개편)
// 설명: 라우터 설정 및 전역 Provider 구성 (InfoBar, Home 등은 하위 페이지로 이동)

import React, { Suspense, lazy } from 'react';
import { BrowserRouter, Routes, Route } from 'react-router-dom';
import './App.css';
import NotFound from './components/NotFound';

// Contexts
import { AuthProvider } from './contexts/AuthContext';
import { ToastProvider } from './contexts/ToastContext';
import { GameProvider } from './contexts/GameDataContext'; // [NEW] 데이터 중앙 관리

// Components (Lazy Load)
const Home = lazy(() => import('./pages/Home'));
const CategorySelect = lazy(() => import('./pages/CategorySelect'));
const GameSearch = lazy(() => import('./pages/GameSearch'));
const GameDetail = lazy(() => import('./components/GameDetail'));
const Login = lazy(() => import('./components/Login'));
const Signup = lazy(() => import('./components/Signup'));
const MyPage = lazy(() => import('./components/MyPage'));
const KioskPage = lazy(() => import('./kiosk/KioskPage'));
const Admin = lazy(() => import('./Admin'));
const EventsListPage = lazy(() => import('./admin/events/EventsListPage'));
const EventDetailPage = lazy(() => import('./admin/events/EventDetailPage'));
const EventPage = lazy(() => import('./event/EventPage'));
const EventApplyPage = lazy(() => import('./event/EventApplyPage'));
const EventTeamJoinPage = lazy(() => import('./event/EventTeamJoinPage'));
const OrgRental = lazy(() => import('./pages/OrgRental'));
const FunHub = lazy(() => import('./fun/FunHub'));
const WorldcupThemes = lazy(() => import('./fun/worldcup/WorldcupThemes'));
const WorldcupPlay = lazy(() => import('./fun/worldcup/WorldcupPlay'));
const WorldcupResult = lazy(() => import('./fun/worldcup/WorldcupResult'));
const WorldcupRanking = lazy(() => import('./fun/worldcup/WorldcupRanking'));
const WorldcupMyReport = lazy(() => import('./fun/worldcup/WorldcupMyReport'));
const QuizIntro = lazy(() => import('./fun/quiz/QuizIntro'));
const QuizPlay = lazy(() => import('./fun/quiz/QuizPlay'));
const QuizResult = lazy(() => import('./fun/quiz/QuizResult'));
const TierMine = lazy(() => import('./fun/tier/TierMine'));
const PickPlay = lazy(() => import('./fun/pick/PickPlay'));
const RecordsPage = lazy(() => import('./fun/records/RecordsPage'));
const TierCommunity = lazy(() => import('./fun/tier/TierCommunity'));
const TierPublic = lazy(() => import('./fun/tier/TierPublic'));

import ProtectedRoute from './components/ProtectedRoute';
import ChunkErrorBoundary from './components/ChunkErrorBoundary';
// [PERF] 첫 페인트 경로에서 제외: 사용자 상호작용 직전까지 불필요
const InstallPromptBanner = lazy(() => import('./components/InstallPromptBanner'));

const PasswordReset = lazy(() => import('./components/PasswordReset'));

function App() {
  return (
    <ToastProvider>
      <AuthProvider>
        <GameProvider>
          <BrowserRouter>
            <Suspense fallback={null}>
              <InstallPromptBanner />
            </Suspense>
            <ChunkErrorBoundary>
              <Suspense fallback={
                <div className="loading-container">
                  <div className="spinner"></div>
                  <p style={{ marginTop: "20px", color: "#666" }}>Loading...</p>
                </div>
              }>
                <Routes>
                  <Route path="/" element={<Home />} />
                  <Route path="/categories" element={<CategorySelect />} />
                  <Route path="/search" element={<GameSearch />} />

                  <Route path="/game/:id" element={<GameDetail />} />
                  <Route path="/mypage" element={<MyPage />} />
                  <Route path="/login" element={<Login />} />
                  <Route path="/signup" element={<Signup />} />
                  <Route path="/reset-password" element={<PasswordReset />} />

                  <Route element={<ProtectedRoute allowedRoles={['admin', 'executive']} />}>
                    <Route path="/admin-secret" element={<Admin />} />
                    <Route path="/admin-secret/events" element={<EventsListPage />} />
                    <Route path="/admin-secret/events/:id" element={<EventDetailPage />} />
                  </Route>

                  <Route path="/event/:slug" element={<EventPage />} />
                  <Route path="/event/:slug/apply" element={<EventApplyPage />} />
                  <Route path="/event/team/:code" element={<EventTeamJoinPage />} />
                  <Route path="/org-rental" element={<OrgRental />} />
                  <Route path="/play" element={<FunHub />} />
                  <Route path="/play/me" element={<WorldcupMyReport />} />
                  <Route path="/play/worldcup" element={<WorldcupThemes />} />
                  <Route path="/play/worldcup/:slug/play" element={<WorldcupPlay />} />
                  <Route path="/play/worldcup/:slug/ranking" element={<WorldcupRanking />} />
                  <Route path="/play/worldcup/r/:runId" element={<WorldcupResult />} />
                  <Route path="/play/quiz" element={<QuizIntro />} />
                  <Route path="/play/quiz/play" element={<QuizPlay />} />
                  <Route path="/play/quiz/r/:id" element={<QuizResult />} />
                  <Route path="/play/pick" element={<PickPlay />} />
                  <Route path="/play/records" element={<RecordsPage />} />
                  <Route path="/play/tier/murder" element={<TierMine />} />
                  <Route path="/play/tier/murder/community" element={<TierCommunity />} />
                  <Route path="/play/tier/murder/u/:userId" element={<TierPublic />} />
                  <Route path="/kiosk" element={<KioskPage />} />
                  <Route path="*" element={<NotFound />} />
                </Routes>
              </Suspense>
            </ChunkErrorBoundary>
          </BrowserRouter>
        </GameProvider>
      </AuthProvider>
    </ToastProvider>
  );
}

export default App;
