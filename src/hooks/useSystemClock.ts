import { useEffect, useState } from "react";
import { listen } from "@tauri-apps/api/event";

export function useSystemClock(use24HourClock: boolean) {
  const [now, setNow] = useState(() => new Date());

  useEffect(() => {
    const timer = setInterval(() => setNow(new Date()), 1000);
    const unlisten = listen("triad-time-change", () => setNow(new Date()));
    return () => {
      clearInterval(timer);
      unlisten.then((u) => u()).catch(() => {});
    };
  }, []);

  const timeText = now.toLocaleTimeString(undefined, {
    hour: "2-digit",
    minute: "2-digit",
    hour12: !use24HourClock,
  });

  const dateText = now.toLocaleDateString(undefined, {
    day: "2-digit",
    month: "2-digit",
    year: "numeric",
  });

  const fullDateText = now.toLocaleDateString(undefined, {
    weekday: "long",
    day: "numeric",
    month: "long",
    year: "numeric",
  });

  return { timeText, dateText, fullDateText };
}
