"use client";

import { useSyncExternalStore } from "react";

/**
 * One shared wall clock, ticking every 250 ms while something subscribes.
 * The server snapshot is 0, so nothing time-dependent renders during SSR and
 * the first client render matches it (no hydration mismatch).
 */
let now = 0;
const listeners = new Set<() => void>();
let timer: ReturnType<typeof setInterval> | undefined;

/** When the page first read the clock (ms). Fixture events are placed relative to it. */
let startedAt = 0;

function tick() {
  now = Date.now();
  listeners.forEach((l) => l());
}

function subscribe(listener: () => void) {
  listeners.add(listener);
  if (!timer) {
    tick();
    timer = setInterval(tick, 250);
  }
  return () => {
    listeners.delete(listener);
    if (listeners.size === 0 && timer) {
      clearInterval(timer);
      timer = undefined;
    }
  };
}

function getSnapshot() {
  if (now === 0) now = Date.now();
  if (startedAt === 0) startedAt = now;
  return now;
}

const getServerSnapshot = () => 0;

/** Current time in ms (0 during SSR). */
export function useNow(): number {
  return useSyncExternalStore(subscribe, getSnapshot, getServerSnapshot);
}

/** When the clock started on this page (ms); 0 during SSR. */
export function clockStartedAt(): number {
  return startedAt;
}
