import { OperatorError, errorMessage } from "@/lib/curated/operator-server";
import { scenarioStatus, setKeepAlive, startScenario, stopScenario } from "@/lib/curated/scenario-server";

/**
 * DEMO ONLY: the volatility scenario runner behind the Scenario panel on /strategy.
 * GET  /api/scenario?from=<n>   run state and output lines from index n
 * POST /api/scenario            { action: "start", phases: string[], pace: number } | { action: "stop" }
 *                               | { action: "keep-alive", on: boolean }
 * Refuses unless OPERATOR_ENABLED=1, the RPC is a demo chain and SCENARIO_DEMO_DIR is set. Never returns a key.
 */
export const dynamic = "force-dynamic";
export const runtime = "nodejs";

export async function GET(req: Request) {
  const from = Number(new URL(req.url).searchParams.get("from") ?? 0);
  return Response.json({ ok: true, ...(await scenarioStatus(Number.isFinite(from) ? from : 0)) });
}

export async function POST(req: Request) {
  let body: Record<string, unknown> = {};
  try {
    body = (await req.json()) as Record<string, unknown>;
  } catch {
    body = {};
  }
  try {
    switch (body.action) {
      case "start": {
        const phases = Array.isArray(body.phases) ? body.phases.map(String) : [];
        return Response.json({ ok: true, ...(await startScenario(phases, Number(body.pace ?? 1))) });
      }
      case "stop":
        return Response.json({ ok: true, ...stopScenario() });
      case "keep-alive":
        return Response.json({ ok: true, ...(await setKeepAlive(body.on === true)) });
      default:
        return Response.json({ ok: false, error: "action must be start, stop or keep-alive." }, { status: 400 });
    }
  } catch (e) {
    const code = e instanceof OperatorError ? e.status : 500;
    return Response.json({ ok: false, error: errorMessage(e) }, { status: code });
  }
}
