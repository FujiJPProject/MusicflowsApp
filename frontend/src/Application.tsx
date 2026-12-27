import { StrictMode } from "react";
import { BrowserRouter, Route, Routes } from "react-router-dom";
import App from "./App";
import DatabaseTestPage from "./pages/dev/DatabaseTestPage";
import AuthCallbackPage from "./pages/auth/AuthCallbackPage";
import AuthTestPage from "./pages/dev/AuthTestPage";
import JobTestPage from "./pages/dev/JobTestPage";
import type { RuntimeConfig } from "./config/runtimeConfig";

export default function Application({
  config,
}: {
  config: RuntimeConfig;
}) {
  // デプロイ先とテスト機能の有効化設定を取得します。
  const isLocal = config.deploymentStage === "local";
  const testsEnabled = config.testPagesEnabled;

  return (
    <StrictMode>
      <BrowserRouter>
        <Routes>
          <Route path="/" element={<App testsEnabled={testsEnabled} />} />

          {/* テスト用ルートは設定で有効な場合のみ登録します。 */}
          {testsEnabled && (
            <Route
              path="/dev/db-test"
              element={<DatabaseTestPage config={config} />}
            />
          )}

          {testsEnabled && (
            <Route
              path="/auth-test"
              element={<AuthTestPage />}
            />
          )}

          {testsEnabled && (
            <Route
              path="/jobtest"
              element={<JobTestPage />}
            />
          )}

          {/* 認証コールバックはローカル以外でのみ受け付けます。 */}
          {testsEnabled && !isLocal && (
            <Route
              path="/auth/callback"
              element={<AuthCallbackPage config={config} />}
            />
          )}

          {/* 未定義のURLにアクセスした場合は404画面を表示します。 */}
          <Route
            path="*"
            element={
              <main>
                <h1>404</h1>
                <p>ページが見つかりません</p>
              </main>
            }
          />
        </Routes>
      </BrowserRouter>
    </StrictMode>
  );
}
