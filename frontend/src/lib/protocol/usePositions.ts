"use client";

import { useCallback, useMemo, useSyncExternalStore } from "react";
import { useAccount } from "wagmi";
import { BRAND } from "@/config/brand";
import { KNOWN_POSITIONS, type KnownPosition } from "./addresses";

interface StoredPosition {
  tokenId: string;
  tickLower: number;
  tickUpper: number;
  label: string;
}

const EMPTY: KnownPosition[] = [];
const listeners = new Set<() => void>();
const cache = new Map<string, { raw: string | null; value: KnownPosition[] }>();

function storageKey(owner: string | undefined) {
  return `${BRAND.storageKey}:positions:${owner?.toLowerCase() ?? "guest"}`;
}

function subscribe(listener: () => void) {
  listeners.add(listener);
  const onStorage = () => listener();
  window.addEventListener("storage", onStorage);
  return () => {
    listeners.delete(listener);
    window.removeEventListener("storage", onStorage);
  };
}

function read(key: string): KnownPosition[] {
  const raw = window.localStorage.getItem(key);
  const hit = cache.get(key);
  if (hit && hit.raw === raw) return hit.value;
  let value = EMPTY;
  if (raw) {
    try {
      value = (JSON.parse(raw) as StoredPosition[]).map((p) => ({ ...p, tokenId: BigInt(p.tokenId) }));
    } catch {
      value = EMPTY;
    }
  }
  cache.set(key, { raw, value });
  return value;
}

/**
 * Positions tracked in this browser for the connected wallet (opened here or
 * added by token ID), plus the protocol's reference positions.
 */
export function usePositions() {
  const { address } = useAccount();
  const key = storageKey(address);

  const stored = useSyncExternalStore(
    subscribe,
    () => read(key),
    () => EMPTY,
  );

  const write = useCallback(
    (next: KnownPosition[]) => {
      const serializable: StoredPosition[] = next.map((p) => ({ ...p, tokenId: p.tokenId.toString() }));
      window.localStorage.setItem(key, JSON.stringify(serializable));
      for (const listener of listeners) listener();
    },
    [key],
  );

  const addPosition = useCallback(
    (position: KnownPosition) => write([...read(key).filter((p) => p.tokenId !== position.tokenId), position]),
    [key, write],
  );

  const removePosition = useCallback(
    (tokenId: bigint) => write(read(key).filter((p) => p.tokenId !== tokenId)),
    [key, write],
  );

  const positions = useMemo(() => {
    const seen = new Set<string>();
    return [...stored, ...KNOWN_POSITIONS].filter((p) => {
      const id = p.tokenId.toString();
      if (seen.has(id)) return false;
      seen.add(id);
      return true;
    });
  }, [stored]);

  const isTracked = useCallback(
    (tokenId: bigint) => stored.some((p) => p.tokenId === tokenId),
    [stored],
  );

  return { positions, addPosition, removePosition, isTracked };
}
