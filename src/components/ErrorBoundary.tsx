import React from "react";
import { invoke } from "@tauri-apps/api/core";
import {
  buildStructuredFrontendError,
  type ErrorBoundaryKind,
  type StructuredFrontendError,
} from "../utils/errorBoundaryState";

export type { ErrorBoundaryKind, StructuredFrontendError };

interface Props {
  kind: ErrorBoundaryKind;
  children: React.ReactNode;
}

interface State {
  hasError: boolean;
  errorMessage: string;
  retryCount: number;
  unrecoverable: boolean;
  nativeRecovered: boolean;
  lastDiagnostic: StructuredFrontendError | null;
}

const MAX_RECOVERABLE_RETRIES = 2;

export class ErrorBoundary extends React.Component<Props, State> {
  state: State = {
    hasError: false,
    errorMessage: "",
    retryCount: 0,
    unrecoverable: false,
    nativeRecovered: false,
    lastDiagnostic: null,
  };

  static getDerivedStateFromError(error: Error): Partial<State> {
    return {
      hasError: true,
      errorMessage: error?.message || "Unexpected UI error",
    };
  }

  componentDidCatch(error: Error, info: React.ErrorInfo): void {
    const diag = buildStructuredFrontendError(
      this.props.kind,
      error,
      info?.componentStack || "",
      this.state.retryCount,
    );

    console.error("[LiquidTaskbar][ErrorBoundary]", diag);
    this.setState({
      unrecoverable: diag.unrecoverable,
      lastDiagnostic: diag,
    });

    invoke<boolean>("report_frontend_error", {
      kind: diag.kind,
      message: diag.message,
      stack: diag.stack,
      componentStack: diag.componentStack,
      retryCount: diag.retryCount,
      unrecoverable: diag.unrecoverable,
    })
      .then((recovered) => {
        if (recovered) {
          this.setState({ nativeRecovered: true });
        }
      })
      .catch(() => {});
  }

  private handleRetry = (): void => {
    this.setState((prev) => ({
      hasError: false,
      errorMessage: "",
      retryCount: prev.retryCount + 1,
      unrecoverable: false,
    }));
  };

  private handleSafeRestore = (): void => {
    const diag = this.state.lastDiagnostic;
    if (this.props.kind === "preview") {
      invoke("hide_window_previews").catch(() => {});
      this.setState({ hasError: false, errorMessage: "" });
      return;
    }
    invoke<boolean>("report_frontend_error", {
      kind: this.props.kind,
      message: diag?.message || this.state.errorMessage || "Manual safe recovery",
      stack: diag?.stack || "",
      componentStack: diag?.componentStack || "",
      retryCount: this.state.retryCount,
      unrecoverable: true,
    })
      .then((recovered) => {
        this.setState({ unrecoverable: true, nativeRecovered: recovered });
      })
      .catch(() => {});
  };

  render(): React.ReactNode {
    if (!this.state.hasError) {
      return this.props.children;
    }

    const isPreview = this.props.kind === "preview";
    return (
      <div
        role="alert"
        data-error-boundary={this.props.kind}
        style={{
          display: "flex",
          alignItems: "center",
          justifyContent: "space-between",
          gap: 10,
          padding: isPreview ? "10px 14px" : "8px 16px",
          borderRadius: 16,
          background: "rgba(22, 24, 30, 0.92)",
          color: "#f4f6fb",
          border: "1px solid rgba(255, 255, 255, 0.16)",
          fontSize: 12,
          fontFamily: "Segoe UI, system-ui, sans-serif",
          width: "100%",
          height: "100%",
          boxSizing: "border-box",
        }}
      >
        <div style={{ overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" }}>
          <strong>{isPreview ? "Preview fallback:" : "Dock UI paused:"}</strong>{" "}
          <span>{this.state.errorMessage}</span>
          {this.state.nativeRecovered && (
            <span style={{ marginLeft: 8, color: "#7ee787" }}>(Native taskbar restored)</span>
          )}
        </div>
        <div style={{ display: "flex", gap: 6, flexShrink: 0 }}>
          {!this.state.unrecoverable && (
            <button
              type="button"
              onClick={this.handleRetry}
              style={{
                padding: "4px 10px",
                borderRadius: 8,
                border: "1px solid rgba(255,255,255,0.22)",
                background: "rgba(255,255,255,0.12)",
                color: "#fff",
                cursor: "pointer",
                fontSize: 11,
              }}
            >
              Retry UI
            </button>
          )}
          <button
            type="button"
            onClick={this.handleSafeRestore}
            style={{
              padding: "4px 10px",
              borderRadius: 8,
              border: "1px solid rgba(255,140,140,0.35)",
              background: "rgba(220,68,68,0.28)",
              color: "#ffd6d6",
              cursor: "pointer",
              fontSize: 11,
            }}
          >
            {isPreview ? "Dismiss" : "Restore Windows Taskbar"}
          </button>
        </div>
      </div>
    );
  }
}
