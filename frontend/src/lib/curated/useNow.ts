"use client";

import { useEffect, useState } from "react";

/** Wall-clock seconds with sub-second resolution, for countdowns and ages. Null until mounted. */
export function useNow(intervalMs = 100) {
  const [now, setNow] = useState<number | null>(null);
  useEffect(() => {
    const id = setInterval(() => setNow(Date.now() / 1000), intervalMs);
    return () => clearInterval(id);
  }, [intervalMs]);
  return now;
}
