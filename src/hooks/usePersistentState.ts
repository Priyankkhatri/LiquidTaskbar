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
      const serialized = JSON.stringify(state);
      if (localStorage.getItem(key) !== serialized) {
        localStorage.setItem(key, serialized);
      }
    } catch {
      // ignore storage quota errors
    }
  }, [key, state]);

  useEffect(() => {
    const onStorage = (e: StorageEvent) => {
      if (e.key !== key || !e.newValue) return;
      try {
        const parsed: unknown = JSON.parse(e.newValue);
        if (Array.isArray(fallback)) {
          if (!Array.isArray(parsed)) return;
          const next = migrate ? migrate(parsed as T, parsed as unknown as Partial<T>) : (parsed as T);
          setState(next);
          return;
        }
        if (isPlainObject(fallback) && isPlainObject(parsed)) {
          const merged = { ...fallback, ...parsed } as T;
          const next = migrate ? migrate(merged, parsed as Partial<T>) : merged;
          setState(next);
        }
      } catch {
        // ignore malformed cross-window storage updates
      }
    };
    window.addEventListener("storage", onStorage);
    return () => window.removeEventListener("storage", onStorage);
  }, [key]);

  return [state, setState] as const;
}
