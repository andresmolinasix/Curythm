/**
 * Server-only, DEMO ONLY: runs the volatility scenario (`script/demo/scenario.py` in the demo checkout) as a child
 * process and keeps its narrated output in memory for the Scenario panel, plus an optional price keep-alive.
 *
 * Off unless OPERATOR_ENABLED=1, the RPC is a demo chain (checked by `operatorContext`), and SCENARIO_DEMO_DIR
 * points at the demo checkout. The runner reads its keys from its own env file (SCENARIO_ENV_FILE, default
 * `script/demo/.out/env.sh` inside SCENARIO_DEMO_DIR); this module never reads, logs or returns a key, and strips
 * the operator's key variables from the child's environment.
 */
import { spawn, type ChildProcess } from "node:child_process";
import { existsSync } from "node:fs";
import path from "node:path";
import { OperatorError, errorMessage, operatorContext, pushPrice } from "./operator-server";

export const SCENARIO_PHASES = ["setup", "calm", "shock", "trend", "stall", "recovery"] as const;
export type ScenarioPhase = (typeof SCENARIO_PHASES)[number];

const MAX_LINES = 2_000;
const KEEPALIVE_MS = 150_000;

interface RunState {
  child: ChildProcess | null;
  runId: number;
  phases: ScenarioPhase[];
  lines: string[];
  startedAt: number | null;
  endedAt: number | null;
  exitCode: number | null;
  stopped: boolean;
  keepAlive: ReturnType<typeof setInterval> | null;
  keepAliveLast: { at: number; ok: boolean; note: string } | null;
}

// Survives Next.js dev reloads of this module.
const g = globalThis as typeof globalThis & { __curatedScenario?: RunState };
const state: RunState = (g.__curatedScenario ??= {
  child: null,
  runId: 0,
  phases: [],
  lines: [],
  startedAt: null,
  endedAt: null,
  exitCode: null,
  stopped: false,
  keepAlive: null,
  keepAliveLast: null,
});

function paths() {
  const dir = process.env.SCENARIO_DEMO_DIR;
  if (!dir) throw new OperatorError(503, "SCENARIO_DEMO_DIR is not set: point it at the demo checkout (the folder with script/demo/scenario.py).");
  const script = path.join(dir, "script", "demo", "scenario.py");
  if (!existsSync(script)) throw new OperatorError(503, "scenario.py was not found under SCENARIO_DEMO_DIR.");
  const envFile = path.resolve(dir, process.env.SCENARIO_ENV_FILE ?? path.join("script", "demo", ".out", "env.sh"));
  if (!existsSync(envFile)) throw new OperatorError(503, "The scenario env file was not found (SCENARIO_ENV_FILE).");
  return { dir, script, envFile };
}

async function guard() {
  await operatorContext();
  return paths();
}

function push(text: string) {
  for (const line of text.replace(/\r/g, "").split("\n")) {
    if (line.trim() === "") continue;
    state.lines.push(line);
  }
  if (state.lines.length > MAX_LINES) state.lines.splice(0, state.lines.length - MAX_LINES);
}

export function running() {
  return state.child !== null;
}

/** Starts the runner with the given phases; refuses while a run is in progress. */
export async function startScenario(phases: string[], pace: number) {
  const { dir, script, envFile } = await guard();
  if (state.child) throw new OperatorError(409, "A scenario is already running.");
  const list = phases.filter((p): p is ScenarioPhase => (SCENARIO_PHASES as readonly string[]).includes(p));
  if (list.length === 0 || list.length !== phases.length) throw new OperatorError(400, `phases must be among ${SCENARIO_PHASES.join(", ")}.`);
  if (!Number.isFinite(pace) || pace < 0 || pace > 5) throw new OperatorError(400, "pace must be between 0 and 5.");

  const env: NodeJS.ProcessEnv = { ...process.env, PYTHONIOENCODING: "utf-8", PYTHONUNBUFFERED: "1" };
  for (const k of Object.keys(env)) if (/KEY/i.test(k)) delete env[k];

  const python = process.env.SCENARIO_PYTHON ?? "python";
  const child = spawn(python, ["-u", script, "--env", envFile, "--phases", list.join(","), "--pace", String(pace)], {
    cwd: dir,
    env,
    windowsHide: true,
  });
  state.runId += 1;
  state.child = child;
  state.phases = list;
  state.lines = [];
  state.startedAt = Date.now();
  state.endedAt = null;
  state.exitCode = null;
  state.stopped = false;

  child.stdout?.on("data", (b: Buffer) => push(b.toString("utf-8")));
  child.stderr?.on("data", (b: Buffer) => push(b.toString("utf-8").split("\n").map((l) => (l ? `   ! ${l}` : l)).join("\n")));
  child.on("error", (e) => {
    push(`   ! could not start ${python}: ${errorMessage(e)}`);
  });
  child.on("close", (code) => {
    state.child = null;
    state.endedAt = Date.now();
    state.exitCode = code;
  });
  return snapshot(0);
}

export function stopScenario() {
  if (state.child) {
    state.stopped = true;
    state.child.kill();
    push("   ! stopped from the Scenario panel");
  }
  return snapshot(0);
}

async function keepAliveTick() {
  if (state.child) return; // the scenario drives the price (and the stall must stay stalled)
  try {
    const r = await pushPrice("follow");
    state.keepAliveLast = { at: Date.now(), ok: true, note: `price ${(Number(BigInt(r.price) / 10n ** 14n) / 1e4).toFixed(2)}` };
  } catch (e) {
    state.keepAliveLast = { at: Date.now(), ok: false, note: errorMessage(e).slice(0, 160) };
  }
}

/** Re-signs the pool's own price every 150 s while no scenario runs, so the vault doesn't pause between runs. */
export async function setKeepAlive(on: boolean) {
  await operatorContext();
  if (on && !state.keepAlive) {
    state.keepAlive = setInterval(() => void keepAliveTick(), KEEPALIVE_MS);
    await keepAliveTick();
  } else if (!on && state.keepAlive) {
    clearInterval(state.keepAlive);
    state.keepAlive = null;
  }
  return snapshot(0);
}

/** Run state plus the output lines from index `from` on. */
export function snapshot(from: number) {
  const start = Math.max(0, Math.min(from, state.lines.length));
  return {
    runId: state.runId,
    running: state.child !== null,
    phases: state.phases,
    startedAt: state.startedAt,
    endedAt: state.endedAt,
    exitCode: state.exitCode,
    stopped: state.stopped,
    total: state.lines.length,
    from: start,
    lines: state.lines.slice(start),
    keepAlive: state.keepAlive !== null,
    keepAliveLast: state.keepAliveLast,
  };
}

/** Whether the panel can run here; the reason if not. */
export async function scenarioStatus(from: number) {
  try {
    await guard();
    return { enabled: true as const, ...snapshot(from) };
  } catch (e) {
    return { enabled: false as const, reason: errorMessage(e), ...snapshot(from) };
  }
}
