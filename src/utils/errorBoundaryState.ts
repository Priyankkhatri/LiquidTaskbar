export type ErrorBoundaryKind = "dock" | "preview";

export interface StructuredFrontendError {
  timestamp: string;
  kind: ErrorBoundaryKind;
  message: string;
  stack: string;
  componentStack: string;
  retryCount: number;
  unrecoverable: boolean;
}

export const MAX_RECOVERABLE_RETRIES = 2;

export function buildStructuredFrontendError(
  kind: ErrorBoundaryKind,
  error: Error,
  componentStack: string,
  retryCount: number,
): StructuredFrontendError {
  return {
    timestamp: new Date().toISOString(),
    kind,
    message: error?.message || "Unexpected UI error",
    stack: error?.stack || "",
    componentStack: componentStack || "",
    retryCount,
    unrecoverable: retryCount >= MAX_RECOVERABLE_RETRIES,
  };
}
