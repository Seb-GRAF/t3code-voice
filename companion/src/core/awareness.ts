// T3's own awareness rule: upstream `projectThreadAwarenessV2` at T3 0.1.19 (the research
// note `research/agent-lifecycle-events.md` explains it). It says whether a thread runs, has
// finished, or waits for the user. The app list (GET /activity), the voice tools and the
// announcements all use it, so they never disagree.

import type { Thread } from "../ports/t3Backend.ts";

export type Awareness =
  | "running"
  | "waiting_for_input"
  | "waiting_for_approval"
  | "completed"
  | "failed";

/** Statuses of a run still doing work. In `waiting`, only the checkpoint capture is left. */
export const LIVE_RUN_STATUSES = new Set(["preparing", "starting", "running", "waiting"]);

/**
 * Null for what T3 keeps silent: a thread that never ran, a queued, interrupted, cancelled
 * or rolled back run, a completed run the user stopped or that had nothing to say, a result
 * the user dismissed in T3, and subagent threads.
 * Upstream's "starting" is "running" here.
 */
export function awarenessOf(thread: Thread): Awareness | null {
  if (thread.parentThreadId !== null) return null;
  const state = stateOf(thread);
  if (state === "completed" && thread.latestRunSilent) return null;
  const finished = state === "completed" || state === "failed";
  if (finished && thread.settled && !backgroundWorkHoldsCompletion(thread)) return null;
  return state;
}

/** What a thread is doing, for the tools that read it (T3's raw status is `Thread.status`). */
export type ReadingStatus = Awareness | "queued" | "idle";

/**
 * T3's state of the thread, also for a result the user dismissed in T3: a tool that reads a
 * thread tells what it is, an announcement only what is news. A run waiting in T3's queue is
 * "queued"; a thread with no run, or whose run was stopped, is "idle".
 */
export function readingStatusOf(thread: Thread): ReadingStatus {
  const state = stateOf(thread);
  if (state !== null) return state;
  return (thread.activeRunStatus ?? thread.status) === "queued" ? "queued" : "idle";
}

/**
 * What one announcement is about: a run that finished, or a request that waits for the
 * user. Null when there is nothing to announce. The key comes from T3's ids, so it is the
 * same after a reconnect or a restart.
 * A run that ended while background work goes on has its key too: T3 still says "running",
 * but the agent may have left decisions to the user. So has one whose background work waits
 * for the user: its last messages say what for.
 */
export function eventKeyOf(thread: Thread): string | null {
  const state = awarenessOf(thread);
  const run = thread.latestRunId ?? thread.updatedAt;
  const runEnded = (thread.activeRunStatus ?? thread.status) === "completed";
  switch (state) {
    case "running":
      return runEnded && !thread.latestRunSilent ? `completed:${run}` : null;
    case "completed":
    case "failed":
      return `${state}:${run}`;
    case "waiting_for_input":
    case "waiting_for_approval":
      if (thread.pendingRequest !== null) return `${state}:${thread.pendingRequest.id}`;
      return runEnded ? `completed:${run}` : `${state}:${run}`;
    default:
      return null;
  }
}

function stateOf(thread: Thread): Awareness | null {
  const request = thread.pendingRequest;
  if (request?.kind === "user_input") return "waiting_for_input";
  if (request !== null && request.kind !== "auth_refresh") return "waiting_for_approval";
  if (thread.backgroundTasks.some((task) => task.needsUserAction)) return "waiting_for_input";
  const runStatus = thread.activeRunStatus ?? thread.status;
  if (LIVE_RUN_STATUSES.has(runStatus)) return "running";
  switch (runStatus) {
    case "completed":
      return backgroundWorkHoldsCompletion(thread) ? "running" : "completed";
    case "failed":
      return "failed";
    default:
      return null;
  }
}

/**
 * Subagents and background tasks wake the agent again, so its run is not over. A command or a
 * monitor holds it only when the agent waits for it: either can be a dev server left running.
 */
function backgroundWorkHoldsCompletion(thread: Thread): boolean {
  return thread.backgroundTasks.some(
    (task) => task.awaited || (task.kind !== "command" && task.kind !== "monitor"),
  );
}
