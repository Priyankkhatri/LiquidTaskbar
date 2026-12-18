import { useCallback, useEffect, useRef, useState } from "react";
import { TriadWeatherSnapshot, TriadWeatherState } from "./triadTypes";

const WEATHER_CACHE_KEY = "liquid_taskbar_weather_cache_v1";
const WEATHER_REFRESH_MS = 20 * 60 * 1000; // 20 minutes
const WEATHER_TIMEOUT_MS = 8000;

export function describeWmoWeather(code: number): string {
  if (code === 0) return "Clear sky";
  if (code <= 2) return "Partly cloudy";
  if (code === 3) return "Overcast";
  if (code === 45 || code === 48) return "Foggy";
  if (code >= 51 && code <= 57) return "Drizzle";
  if (code >= 61 && code <= 67) return "Rain";
  if (code >= 71 && code <= 77) return "Snow";
  if (code >= 80 && code <= 82) return "Rain showers";
  if (code >= 85 && code <= 86) return "Snow showers";
  if (code >= 95) return "Thunderstorm";
  return "Cloudy";
}

function readCachedWeather(locationQuery: string): TriadWeatherSnapshot | null {
  try {
    const raw = window.localStorage.getItem(WEATHER_CACHE_KEY);
    if (!raw) return null;
    const parsed = JSON.parse(raw) as TriadWeatherSnapshot;
    if (
      parsed &&
      typeof parsed.locationQuery === "string" &&
      parsed.locationQuery.toLowerCase() === locationQuery.trim().toLowerCase() &&
      typeof parsed.tempC === "number"
    ) {
      return parsed;
    }
  } catch {
    // Ignore malformed cache
  }
  return null;
}

function writeCachedWeather(snap: TriadWeatherSnapshot) {
  try {
    window.localStorage.setItem(WEATHER_CACHE_KEY, JSON.stringify(snap));
  } catch {
    // Ignore storage quota errors
  }
}

export function useTriadWeather(
  enabled: boolean,
  location: string,
  isPrimaryOwner = true,
): TriadWeatherState & { refresh: () => void } {
  const trimmedLoc = location.trim();
  const [snapshot, setSnapshot] = useState<TriadWeatherSnapshot | null>(() =>
    enabled && trimmedLoc ? readCachedWeather(trimmedLoc) : null,
  );
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [refreshSeq, setRefreshSeq] = useState(0);
  const inflightRef = useRef(false);

  const refresh = useCallback(() => {
    setRefreshSeq((n) => n + 1);
  }, []);

  // Secondary monitor windows subscribe to primary's cached snapshot via storage events (zero duplicate polling)
  useEffect(() => {
    if (isPrimaryOwner) return;
    if (!enabled || !trimmedLoc) {
      setSnapshot(null);
      setError(null);
      return;
    }
    setSnapshot(readCachedWeather(trimmedLoc));
    const onStorage = (e: StorageEvent) => {
      if (e.key !== WEATHER_CACHE_KEY || !e.newValue) return;
      setSnapshot(readCachedWeather(trimmedLoc));
    };
    window.addEventListener("storage", onStorage);
    return () => window.removeEventListener("storage", onStorage);
  }, [isPrimaryOwner, enabled, trimmedLoc]);

  useEffect(() => {
    if (!isPrimaryOwner) return;
    if (!enabled) {
      setLoading(false);
      setError(null);
      return;
    }
    if (!trimmedLoc) {
      setSnapshot(null);
      setLoading(false);
      setError(null);
      return;
    }

    const cached = readCachedWeather(trimmedLoc);
    if (cached) {
      setSnapshot(cached);
    }

    let cancelled = false;
    const fetchWeather = async () => {
      if (inflightRef.current) return;
      inflightRef.current = true;
      setLoading(true);
      setError(null);

      const ctrl = new AbortController();
      const timer = window.setTimeout(() => ctrl.abort(), WEATHER_TIMEOUT_MS);

      try {
        const geoUrl = `https://geocoding-api.open-meteo.com/v1/search?name=${encodeURIComponent(trimmedLoc)}&count=1&language=en&format=json`;
        const geoRes = await fetch(geoUrl, { signal: ctrl.signal });
        if (!geoRes.ok) throw new Error(`Geocoding HTTP ${geoRes.status}`);
        const geoJson = (await geoRes.json()) as {
          results?: Array<{ name: string; country_code?: string; latitude: number; longitude: number }>;
        };
        const hit = geoJson.results?.[0];
        if (!hit) {
          throw new Error(`Location "${trimmedLoc}" not found`);
        }

        const fcUrl = `https://api.open-meteo.com/v1/forecast?latitude=${hit.latitude}&longitude=${hit.longitude}&current=temperature_2m,relative_humidity_2m,apparent_temperature,is_day,weather_code,wind_speed_10m`;
        const fcRes = await fetch(fcUrl, { signal: ctrl.signal });
        if (!fcRes.ok) throw new Error(`Weather HTTP ${fcRes.status}`);
        const fcJson = (await fcRes.json()) as {
          current?: {
            temperature_2m?: number;
            apparent_temperature?: number;
            relative_humidity_2m?: number;
            wind_speed_10m?: number;
            weather_code?: number;
            is_day?: number;
          };
        };
        const cur = fcJson.current;
        if (!cur || typeof cur.temperature_2m !== "number") {
          throw new Error("Weather payload incomplete");
        }

        const next: TriadWeatherSnapshot = {
          locationQuery: trimmedLoc,
          resolvedName: hit.country_code ? `${hit.name}, ${hit.country_code}` : hit.name,
          tempC: Math.round(cur.temperature_2m),
          feelsLikeC: Math.round(cur.apparent_temperature ?? cur.temperature_2m),
          humidity: Math.round(cur.relative_humidity_2m ?? 0),
          windKmh: Math.round(cur.wind_speed_10m ?? 0),
          weatherCode: cur.weather_code ?? 0,
          isDay: (cur.is_day ?? 1) === 1,
          updatedAtMs: Date.now(),
          isStale: false,
        };

        if (!cancelled) {
          writeCachedWeather(next);
          setSnapshot(next);
          setError(null);
        }
      } catch (err) {
        if (!cancelled) {
          const msg = err instanceof Error ? err.message : "Weather unavailable";
          setError(msg);
          setSnapshot((prev) => (prev ? { ...prev, isStale: true } : prev));
        }
      } finally {
        window.clearTimeout(timer);
        inflightRef.current = false;
        if (!cancelled) {
          setLoading(false);
        }
      }
    };

    void fetchWeather();
    const id = window.setInterval(() => void fetchWeather(), WEATHER_REFRESH_MS);

    return () => {
      cancelled = true;
      window.clearInterval(id);
    };
  }, [isPrimaryOwner, enabled, trimmedLoc, refreshSeq]);

  return {
    enabled,
    location: trimmedLoc,
    snapshot,
    loading,
    error,
    refresh,
  };
}
