import {
  OperatorError,
  deployIdle,
  errorMessage,
  pushOutOfRange,
  pushPrice,
  recentre,
  reportHedge,
  status,
  swapPreset,
  type PushMode,
  type SwapPreset,
} from "@/lib/curated/operator-server";

/**
 * Demo operator: keeper steps run server-side with throwaway keys from non-public env vars.
 * GET  /api/operator/status
 * POST /api/operator/{push-price | deploy-idle | swap | out-of-range | recentre | report-hedge}
 * Refuses unless OPERATOR_ENABLED=1 and the RPC is chain 1301 or 31337. Never returns or logs a key.
 */
export const dynamic = "force-dynamic";
export const runtime = "nodejs";

type Params = { params: Promise<{ action: string }> };

function fail(e: unknown) {
  const code = e instanceof OperatorError ? e.status : 500;
  return Response.json({ ok: false, error: errorMessage(e) }, { status: code });
}

export async function GET(_req: Request, { params }: Params) {
  const { action } = await params;
  if (action !== "status") return Response.json({ ok: false, error: "Unknown action." }, { status: 404 });
  try {
    return Response.json({ ok: true, ...(await status()) });
  } catch (e) {
    if (e instanceof OperatorError && e.status === 403) return Response.json({ ok: false, enabled: false, error: e.message }, { status: 200 });
    return fail(e);
  }
}

export async function POST(req: Request, { params }: Params) {
  const { action } = await params;
  let body: Record<string, unknown> = {};
  try {
    body = (await req.json()) as Record<string, unknown>;
  } catch {
    body = {};
  }
  try {
    switch (action) {
      case "push-price": {
        const mode = String(body.mode ?? "") as PushMode;
        if (!["up", "down", "follow", "custom"].includes(mode)) throw new OperatorError(400, "mode must be up, down, follow or custom.");
        return Response.json({ ok: true, ...(await pushPrice(mode, Number(body.bps))) });
      }
      case "deploy-idle":
        return Response.json({ ok: true, ...(await deployIdle()) });
      case "swap":
        return Response.json({ ok: true, ...(await swapPreset(String(body.preset ?? "") as SwapPreset)) });
      case "out-of-range":
        return Response.json({ ok: true, ...(await pushOutOfRange()) });
      case "recentre":
        return Response.json({ ok: true, ...(await recentre()) });
      case "report-hedge":
        return Response.json({ ok: true, ...(await reportHedge()) });
      default:
        return Response.json({ ok: false, error: "Unknown action." }, { status: 404 });
    }
  } catch (e) {
    return fail(e);
  }
}
