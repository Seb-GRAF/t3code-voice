// PlanQuota adapter: reads the ChatGPT plan's quota with `account/rateLimits/read`, on a
// short-lived `codex app-server` (#56).

import {
  type CodexProblem,
  type PlanQuota,
  PlanQuotaError,
  type PlanQuotaReading,
} from "../../ports/planQuota.ts";
import {
  ANSWER_TIMEOUT_MS,
  type CodexAppServerOptions,
  type CodexRpc,
  CodexRpcError,
  CodexVersionError,
  startPinnedCodex,
  type WireJson,
  withTimeout,
} from "./codexRpc.ts";

/** Lengths of the plan's windows, in minutes. */
const FIVE_HOURS = 300;
const WEEK = 10_080;

/** JSON-RPC's "invalid request": Codex answers it to a quota read without a ChatGPT login. */
const INVALID_REQUEST = -32600;

export class CodexPlanQuota implements PlanQuota {
  private readonly options: CodexAppServerOptions;

  constructor(options: CodexAppServerOptions) {
    this.options = options;
  }

  async read(): Promise<PlanQuotaReading> {
    let rpc: CodexRpc | null = null;
    try {
      rpc = await startPinnedCodex(this.options);
      const limits = await withTimeout(
        this.options.clock,
        ANSWER_TIMEOUT_MS,
        rpc.request("account/rateLimits/read", { excludeResetCreditDetails: true }),
        "codex did not return the quota in time",
      );
      return readingOf(limits);
    } catch (error) {
      const message = error instanceof Error ? error.message : String(error);
      // Codex starts without a login, then refuses the read with a code only.
      const hint = error instanceof CodexRpcError ? "; is `codex login` done for this user?" : "";
      throw new PlanQuotaError(
        `Codex cannot read the plan's quota: ${message}${hint}`,
        problemOf(error),
      );
    } finally {
      rpc?.close();
    }
  }
}

function problemOf(error: unknown): CodexProblem {
  if (error instanceof CodexVersionError) return "codex_version";
  if (error instanceof CodexRpcError && error.code === INVALID_REQUEST) return "codex_login";
  return "codex_silent";
}

function readingOf(limits: WireJson): PlanQuotaReading {
  // The `codex` bucket is the one voice and the coding agents draw from.
  const snapshot = limits?.rateLimitsByLimitId?.codex ?? limits?.rateLimits;
  const reachedType = snapshot?.rateLimitReachedType;
  // A plan with a weekly limit only has it as `primary`, so the length tells which is which.
  const windowOf = (minutes: number) =>
    [snapshot?.primary, snapshot?.secondary].find((each) => each?.windowDurationMins === minutes);
  return {
    fiveHourPercentLeft: percentLeft(windowOf(FIVE_HOURS)),
    weekPercentLeft: percentLeft(windowOf(WEEK)),
    fiveHourBackAt: backAt(windowOf(FIVE_HOURS)),
    weekBackAt: backAt(windowOf(WEEK)),
    // Codex says null means "unknown": only an explicit true lets voice draw from the plan.
    limitReached:
      limits?.ordinaryUsageAllowed !== true || (reachedType !== null && reachedType !== undefined),
  };
}

function percentLeft(window: WireJson): number | null {
  if (typeof window?.usedPercent !== "number") return null;
  return Math.min(100, Math.max(0, 100 - window.usedPercent));
}

function backAt(window: WireJson): string | null {
  if (typeof window?.resetsAt !== "number") return null;
  return new Date(window.resetsAt * 1_000).toISOString();
}
