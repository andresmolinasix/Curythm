"use client";

import { useSyncExternalStore } from "react";
import { createSafetyStore } from "./safety-fixture";

/**
 * Screen 6's data: oracle.read() and heldSince() (A4), quorum, the hook's config and surchargePaused, the
 * pool-vs-oracle deviation, the Guardian's flags, and the Alert / PriceUpdated / UpdateHeld / SurchargePausedSet
 * feed. Served by the fixture simulation until the stack is deployed; the on-chain version keeps this shape (C4).
 */
const store = createSafetyStore();

export function useSafety() {
  const state = useSyncExternalStore(store.subscribe, store.getSnapshot, store.getServerSnapshot);
  return { state, params: store.params, dispatch: store.dispatch, advance: store.advance, source: "fixture" as const };
}
