/**
 * A one-second simulation behind `useSyncExternalStore`, shared by the fixture screens until the stack is
 * deployed (C1/C2). Each store keeps its own state; the clock is the wall clock, whole seconds like
 * `block.timestamp`.
 */

export type Rng = () => number;

export function mulberry32(seed: number): Rng {
  let a = seed >>> 0;
  return () => {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

export function gaussian(rng: Rng) {
  const u = Math.max(rng(), 1e-12);
  return Math.sqrt(-2 * Math.log(u)) * Math.cos(2 * Math.PI * rng());
}

export function poisson(rng: Rng, lambda: number) {
  const l = Math.exp(-lambda);
  let k = 0;
  let p = 1;
  do {
    k++;
    p *= rng();
  } while (p > l);
  return k - 1;
}

const MAX_CATCH_UP_S = 30;

/**
 * @param init   state at `t0` (unix seconds)
 * @param step   advance one second; `action` is the queued demo action, if any
 * @param warmupS seconds simulated before first paint so counters and feeds aren't empty
 */
export function createSimStore<S extends { t: number }, A>(opts: {
  init: (t0: number, rng: Rng) => S;
  step: (prev: S, rng: Rng, action: A | undefined) => S;
  warmupS: number;
  seed: number;
}) {
  let state: S | null = null;
  let timer: ReturnType<typeof setInterval> | undefined;
  let pending: A | undefined;
  const listeners = new Set<() => void>();
  const rng = mulberry32(opts.seed);
  let offset = 0; // seconds skipped ahead with `advance`
  const nowS = () => Math.floor(Date.now() / 1000) + offset;

  const tick = () => {
    const target = nowS();
    let s = state ?? opts.init(target - opts.warmupS, rng);
    if (target - s.t > MAX_CATCH_UP_S && state) s = { ...s, t: target - MAX_CATCH_UP_S }; // tab was asleep
    while (s.t < target) {
      const action = pending;
      pending = undefined;
      s = opts.step(s, rng, action);
    }
    if (s === state) return;
    state = s;
    listeners.forEach((l) => l());
  };

  return {
    subscribe(listener: () => void) {
      listeners.add(listener);
      if (listeners.size === 1) {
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
    },
    getSnapshot: () => state,
    getServerSnapshot: () => null,
    /** Queue a demo action; it runs in the next simulated second. */
    dispatch(action: A) {
      pending = action;
    },
    /** Demo only: simulate the next `seconds` at once, then keep running from there. */
    advance(seconds: number) {
      if (!state) return;
      let s = state;
      for (let i = 0; i < seconds; i++) s = opts.step(s, rng, undefined);
      offset += seconds;
      state = s;
      listeners.forEach((l) => l());
    },
  };
}
