// Which engine a voice session opens on (#56). The plan engine draws from the ChatGPT plan's
// quota, which the coding agents share: voice must leave them enough of it.

import type { PlanQuotaReading } from "../ports/planQuota.ts";

export interface QuotaRefusal {
  /** For the log. */
  why: string;
  /** When enough of the quota is back (ISO date), or null when the plan does not say. */
  backAt: string | null;
}

/** Why the plan engine must not be used, or null when it may. */
export function planQuotaRefusal(
  reading: PlanQuotaReading,
  minPercentLeft: number,
): QuotaRefusal | null {
  // Some plans have a weekly limit only.
  const windows = [
    { left: reading.fiveHourPercentLeft, backAt: reading.fiveHourBackAt },
    { left: reading.weekPercentLeft, backAt: reading.weekBackAt },
  ].flatMap(({ left, backAt }) => (left === null ? [] : [{ left, backAt }]));
  const short = windows.filter(({ left }) => left < minPercentLeft);
  const backAt =
    short
      .flatMap((window) => window.backAt ?? [])
      .sort()
      .at(-1) ?? null;
  if (reading.limitReached) return { why: "the plan says a limit is reached", backAt };
  if (windows.length === 0) return { why: "the plan reports no limit", backAt };
  if (short.length === 0) return null;
  const left = Math.min(...short.map((window) => window.left));
  return { why: `${left} % of the plan's quota is left, under ${minPercentLeft} %`, backAt };
}
