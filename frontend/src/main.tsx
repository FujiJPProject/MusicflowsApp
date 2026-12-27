import { createRoot } from "react-dom/client";
import Application from "./Application";
import { loadRuntimeConfig } from "./config/runtimeConfig";
import "./index.css";

// Reactの描画先を取得し、ルートを初期化します。
const rootElement = document.getElementById("root");

if (!rootElement) {
  throw new Error("root要素がありません");
}

const root = createRoot(rootElement);

// ランタイム設定の読み込み後にアプリを描画します。
loadRuntimeConfig()
  .then((config) => {
    root.render(<Application config={config} />);
  })
  .catch((cause: unknown) => {
    const message =
      cause instanceof Error
        ? cause.message
        : String(cause);

    // 設定の読み込みに失敗した場合は、エラー内容を画面に表示します。
    root.render(
      <main>
        <h1>アプリケーション設定エラー</h1>
        <p role="alert">{message}</p>
      </main>,
    );
  });
