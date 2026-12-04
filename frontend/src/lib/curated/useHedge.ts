"use client";

import { useSyncExternalStore } from "react";
import { createHedgeStore } from "./hedge-fixture";

/**
 * Screen 5's data: riskState.deltaBook and hedgePosition, hedgeBand(), HedgeReporter.latest(), the NAV breakdown
 * and the HedgeIntentRaised / HedgeReported / HedgePositionSet feed. Served by the fixture simulation until the
 * stack is deployed; the on-chain version keeps this shape (C4).
 */
const store = createHedgeStore();

export function useHedge() {
  const state = useSyncExternalStore(store.subscribe, store.getSnapshot, store.getServerSnapshot);
  return { state, params: store.params, movePrice: store.movePrice, source: "fixture" as const };
}
