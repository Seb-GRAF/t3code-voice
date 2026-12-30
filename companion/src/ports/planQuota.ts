// The quota of the ChatGPT plan that the Codex voice engine draws from (#56). The coding
// agents share it, so voice must leave them enough: the core picks the API engine when
// too little is left.

/** What is left of the plan's quota, in whole percents (0 to 100). */
export interface PlanQuotaReading {
  /** Left in the 5-hour window, or null when the plan reports no such window. */
  fiveHourPercentLeft: number | null;
  /** Left in the weekly window, or null when the plan reports no such window. */
  weekPercentLeft: number | null;
  /** When the 5-hour window starts again (ISO date), or null when the plan does not say. */
  fiveHourBackAt: string | null;
  weekBackAt: string | null;
  /** A limit is reached, or the plan does not say usage is allowed: no session may draw from it. */
  limitReached: boolean;
}

export interface PlanQuota {
  /** Throws PlanQuotaError when the quota cannot be read. */
  read(): Promise<PlanQuotaReading>;
}

/**
 * Codex is not logged in to ChatGPT, is not a tested version, or does not answer. An expired
 * login and a Mac without a network both count as no answer: Codex does not tell them apart.
 */
export type CodexProblem = "codex_login" | "codex_version" | "codex_silent";

/** The quota could not be read. The message holds no secret and ends without a period. */
export class PlanQuotaError extends Error {
  readonly problem: CodexProblem;

  constructor(message: string, problem: CodexProblem) {
    super(message);
    this.name = "PlanQuotaError";
    this.problem = problem;
  }
}
