// The user's answers to the decisions an agent left them, from the app or by voice: the
// agent gets one of the two.

import type { Thread } from "../ports/t3Backend.ts";
import { type Decisions, openDecisions } from "./activity.ts";

export class DecisionAnswers {
  private readonly registry: Decisions;
  /** The last answer sent to each thread, by thread id. */
  private readonly last = new Map<string, { by: string; lastUserMessageAt: string | null }>();

  constructor(registry: Decisions) {
    this.registry = registry;
  }

  /**
   * Whether an answer can go: `decisions`, or any without them, are still open. `by` is the
   * app's command id, or "voice": the one that answered can send it again, or correct it.
   */
  take(by: string, thread: Thread, decisions: string[] = []): boolean {
    const last = this.last.get(thread.id);
    const open = openDecisions(this.registry, thread);
    if (open.length === 0 || decisions.some((decision) => !open.includes(decision))) {
      return last?.by === by;
    }
    // T3 shows an answer a moment after it took it: until then, the decisions look open.
    if (last?.lastUserMessageAt === thread.lastUserMessageAt && last.by !== by) return false;
    this.last.set(thread.id, { by, lastUserMessageAt: thread.lastUserMessageAt });
    return true;
  }

  /** T3 did not take the answer: another one can go. */
  release(threadId: string): void {
    this.last.delete(threadId);
  }
}
