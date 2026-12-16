import React from "react";
import ReactDOM from "react-dom/client";
import App from "./App";
import { ErrorBoundary } from "./components/ErrorBoundary";
import { PreviewWindowApp } from "./components/preview/PreviewWindowApp";
import "./styles.css";

const isPreviewWindow =
  typeof window !== "undefined" &&
  new URLSearchParams(window.location.search).get("window") === "preview";

ReactDOM.createRoot(document.getElementById("root") as HTMLElement).render(
  <React.StrictMode>
    <ErrorBoundary kind={isPreviewWindow ? "preview" : "dock"}>
      {isPreviewWindow ? <PreviewWindowApp /> : <App />}
    </ErrorBoundary>
  </React.StrictMode>,
);
