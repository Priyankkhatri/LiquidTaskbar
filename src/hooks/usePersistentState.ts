import { useEffect, useState } from "react";

function isPlainObject(v: unknown): v is Record<string, unknown> {
  return typeof v === "object" && v !== null && !Array.isArray(v);
}

export function usePersistentState<T>(
  key: string,
  fallback: T,
  migrate?: (merged: T, rawSaved: Partial<T> | null) => T,
) {
  const [state, setState] = useState<T>(() => {
    try {
      const saved = localStorage.getItem(key);
      if (!saved) {
        return migrate ? migrate(fallback, null) : fallback;
      }
      const parsed: unknown = JSON.parse(saved);
      if (Array.isArray(fallback)) {
        if (!Array.isArray(parsed)) {
          return migrate ? migrate(fallback, null) : fallback;
        }
        return migrate ? migrate(parsed as T, parsed as unknown as Partial<T>) : (parsed as T);
      }
      if (isPlainObject(fallback)) {
        if (!isPlainObject(parsed)) {
          return migrate ? migrate(fallback, null) : fallback;
        }
        const merged = { ...fallback, ...parsed } as T;
        return migrate ? migrate(merged, parsed as Partial<T>) : merged;
      }
      return parsed === null || parsed === undefined ? fallback : (parsed as T);
    } catch {
      return fallback;
    }
  });

  useEffect(() => {
    try {
      localStorage.setItem(key, JSON.stringify(state));
    } catch {
      // ignore storage quota errors
    }
  }, [key, state]);

  return [state, setState] as const;
}
