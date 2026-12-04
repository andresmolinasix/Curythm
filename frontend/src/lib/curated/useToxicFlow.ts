"use client";

import { useSyncExternalStore } from "react";
import { createFlowStore } from "./flow-fixture";

/**
 * Screen 4's data: RiskEngine.riskState, the oracle's lastMove, the trigger parameters and the
 * SwapClassified / PriceUpdated feed. Served by the fixture simulation until the stack is deployed;
 * the on-chain version keeps this return shape and swaps the source for wagmi reads and getLogs (C4).
 */
const store = createFlowStore();

export function useToxicFlow() {
  const state = useSyncExternalStore(store.subscribe, store.getSnapshot, store.getServerSnapshot);
  return { state, params: store.params, pushMove: store.pushMove, source: "fixture" as const };
}
