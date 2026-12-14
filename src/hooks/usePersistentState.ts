import { useEffect, useState } from "react";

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
      const parsed = JSON.parse(saved);
      const merged =
        typeof fallback === "object" && fallback !== null && !Array.isArray(fallback)
          ? { ...fallback, ...parsed }
          : parsed;
      return migrate ? migrate(merged as T, parsed as Partial<T>) : (merged as T);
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
