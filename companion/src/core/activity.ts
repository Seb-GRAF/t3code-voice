// The small task list the app shows (GET /activity): what runs now, and what finished
// in the last 24 hours. The voice tools read the full lists.

import type { Activity, ActivityItem, ActivityState } from "../ports/apiServer.ts";
import type { Thread } from "../ports/t3Backend.ts";
import type { TaskRegistry } from "../ports/taskRegistry.ts";
import { causeOf } from "./announcementText.ts";
import { awarenessOf, eventKeyOf } from "./awareness.ts";
import type { ShellState } from "./shellState.ts";

/** Threads per list, the latest first. */
const MAX_PER_LIST = 10;
const FINISHED_SINCE_MS = 24 * 3_600_000;

export type Decisions = Pick<TaskRegistry, "decisionsSince">;

export function activityOf(state: ShellState, registry: Decisions, now: Date): Activity {
  const { running, finished } = allActivity(state, registry);
  return {
    running: running.slice(0, MAX_PER_LIST),
    finished: finishedSince24Hours(finished, now).slice(0, MAX_PER_LIST),
  };
}

/** The items that finished in the 24 hours before `now`. */
export function finishedSince24Hours(items: ActivityItem[], now: Date): ActivityItem[] {
  const since = new Date(now.getTime() - FINISHED_SINCE_MS).toISOString();
  return items.filter((item) => item.updatedAt >= since);
}

/** What the agent left to the user, until they write in the thread or dismiss it in T3. */
export function openDecisions(registry: Decisions, thread: Thread): string[] {
  return thread.settled ? [] : registry.decisionsSince(thread.id, thread.lastUserMessageAt);
}

/**
 * T3's awareness of the thread. One whose agent left decisions to the user waits for them,
 * even when its run is over.
 */
export function activityStateOf(registry: Decisions, thread: Thread): ActivityState | null {
  const awareness = awarenessOf(thread);
  return (awareness === "completed" || awareness === "running") &&
    openDecisions(registry, thread).length > 0
    ? "waiting_for_input"
    : awareness;
}

/** What the task's last run gave, in a few words, or null when no summary tells it. */
export function resultOf(
  shell: ShellState,
  registry: Pick<TaskRegistry, "summaryOf">,
  item: ActivityItem,
): string | null {
  const thread = shell.threads.get(item.threadId);
  if (thread === undefined) return null;
  if (item.state === "failed") return causeOf(thread.lastError);
  const eventKey = eventKeyOf(thread);
  return eventKey === null ? null : (registry.summaryOf(thread.id, eventKey)?.result ?? null);
}

/** Every top-level thread T3's awareness rule reports, the latest first, with no limit. */
export function allActivity(state: ShellState, registry: Decisions): Activity {
  const running: ActivityItem[] = [];
  const finished: ActivityItem[] = [];
  for (const thread of state.topLevelThreads()) {
    const threadState = activityStateOf(registry, thread);
    if (threadState === null) continue;
    const item: ActivityItem = {
      threadId: thread.id,
      title: thread.title,
      project: state.projects.get(thread.projectId)?.title ?? null,
      state: threadState,
      updatedAt: thread.updatedAt,
    };
    if (threadState === "completed" || threadState === "failed") finished.push(item);
    else running.push(item);
  }
  return { running, finished };
}
