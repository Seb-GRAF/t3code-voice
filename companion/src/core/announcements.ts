// Watches T3's state and announces the news of every task: a run that completed, the decisions
// it left to the user, a run that failed, a question or a permission request that waits for
// them. A thread the user did not start by voice is followed at its first news, unless they
// silenced it.
//
// A completion is announced only once it stayed completed for 5 s: a run can end moments before
// its continuation starts (T3's own relay waits the same). Each event has a key made of T3's
// ids, kept in the registry once told, so a reconnect or a restart never tells it again.

import type { Clock } from "../ports/clock.ts";
import type { AgentRequest, T3Backend, Thread } from "../ports/t3Backend.ts";
import type { FollowedTask, TaskRegistry } from "../ports/taskRegistry.ts";
import { openDecisions } from "./activity.ts";
import type { AnnouncementQueue } from "./announcementQueue.ts";
import type { Announcement } from "./announcementText.ts";
import { awarenessOf, eventKeyOf } from "./awareness.ts";
import { errorKind } from "./secrets.ts";
import type { ShellState } from "./shellState.ts";
import { chooseSpokenName } from "./spokenNames.ts";
import type { TaskSummaries } from "./taskSummaries.ts";

export interface TaskWatcherOptions {
  backend: Pick<T3Backend, "readRequest">;
  registry: TaskRegistry;
  /** The current T3 state, or null while the companion is not connected to T3. */
  shell(): ShellState | null;
  summaries: TaskSummaries;
  queue: AnnouncementQueue;
  clock: Clock;
  /** Operational lines only: never a spoken name, a summary or a title. */
  log(line: string): void;
}

/** How long a completion must last before it is announced. */
const SETTLE_MS = 5_000;

export class TaskWatcher {
  private readonly options: TaskWatcherOptions;
  /** Completions waiting out their 5 s, by thread id. */
  private readonly settling = new Map<string, { eventKey: string; cancel: () => void }>();
  /** Announcements being prepared (their summary is being made), by thread id. */
  private readonly preparing = new Map<string, string>();
  /** Ended runs with no new decision while background work goes on: no news yet, by thread id. */
  private readonly undecided = new Map<string, string>();
  /** The event of each thread when the companion started: old news, by thread id. */
  private oldNews: Map<string, string | null> | null = null;
  /** Set by stop: the registry is about to close, so nothing more is announced. */
  private stopped = false;

  constructor(options: TaskWatcherOptions) {
    this.options = options;
  }

  /** Looks at every task. Call it after each change of T3's state. */
  check(): void {
    const shell = this.options.shell();
    if (shell === null || this.stopped) return;
    this.followNews(shell);
    const tasks = this.options.registry.followedTasks();
    for (const [threadId, settling] of this.settling) {
      if (!tasks.some((task) => task.threadId === threadId)) {
        settling.cancel();
        this.settling.delete(threadId);
      }
    }
    for (const task of tasks) {
      const thread = shell.threads.get(task.threadId);
      if (thread === undefined) continue;
      // Every thread with news is followed, so the names of archived ones must be freed.
      if (thread.archived) this.options.registry.unfollow(thread.id);
      else this.checkTask(task, thread);
    }
  }

  /** Cancels the completions still settling, and ignores T3 from now on: the companion is stopping. */
  stop(): void {
    this.stopped = true;
    for (const settling of this.settling.values()) settling.cancel();
    this.settling.clear();
  }

  private followNews(shell: ShellState) {
    const { registry, clock } = this.options;
    const threads = shell.topLevelThreads();
    if (this.oldNews === null) {
      this.oldNews = new Map(threads.map((thread) => [thread.id, eventKeyOf(thread)]));
      return;
    }
    const followed = registry.followedTasks();
    for (const thread of threads) {
      const eventKey = eventKeyOf(thread);
      if (
        eventKey === null ||
        eventKey === this.oldNews.get(thread.id) ||
        followed.some((task) => task.threadId === thread.id) ||
        registry.isSilenced(thread.id)
      ) {
        continue;
      }
      const task: FollowedTask = {
        threadId: thread.id,
        projectId: thread.projectId,
        spokenName: chooseSpokenName({
          proposed: thread.title,
          source: thread.title,
          project: shell.projects.get(thread.projectId)?.title ?? "",
          taken: followed.map((other) => other.spokenName),
        }),
        origin: "followed",
        lastAnnouncedState: null,
        lastEventKey: null,
        cursor: null,
        followedAt: new Date(clock.now()).toISOString(),
      };
      registry.follow(task);
      followed.push(task);
    }
  }

  private checkTask(task: FollowedTask, thread: Thread) {
    const eventKey = eventKeyOf(thread);
    const settling = this.settling.get(task.threadId);
    if (settling !== undefined && settling.eventKey !== eventKey) {
      // The run went on, or something else happened: that completion was not the end.
      settling.cancel();
      this.settling.delete(task.threadId);
    }
    const state = awarenessOf(thread);
    if (
      eventKey === null ||
      eventKey === task.lastEventKey ||
      (state === "running" && this.undecided.get(task.threadId) === eventKey) ||
      this.settling.has(task.threadId) ||
      this.preparing.get(task.threadId) === eventKey ||
      this.options.queue.isPending(task.threadId, eventKey)
    ) {
      return;
    }
    if (state === "completed" || state === "running") {
      const cancel = this.options.clock.schedule(SETTLE_MS, () => {
        this.settling.delete(task.threadId);
        this.settled(task.threadId, eventKey);
      });
      this.settling.set(task.threadId, { eventKey, cancel });
      return;
    }
    this.prepare(task, thread, eventKey);
  }

  /** The 5 s are over: announces the completion if it is still the thread's current state. */
  private settled(threadId: string, eventKey: string) {
    // While T3 is away, the next snapshot runs check() and settles the completion again.
    const thread = this.options.shell()?.threads.get(threadId);
    const task = this.followed(threadId);
    if (thread === undefined || task === undefined || eventKeyOf(thread) !== eventKey) return;
    this.prepare(task, thread, eventKey);
  }

  private prepare(task: FollowedTask, thread: Thread, eventKey: string) {
    this.preparing.set(task.threadId, eventKey);
    this.announcementOf(task, thread, eventKey)
      .then((announcement) => {
        if (this.stopped) return;
        if (announcement === null) this.undecided.set(task.threadId, eventKey);
        else this.options.queue.announce(announcement);
      })
      .catch((error) => {
        this.options.log(
          `t3-voice: could not announce thread ${task.threadId} (${errorKind(error)}).`,
        );
      })
      .finally(() => {
        if (this.preparing.get(task.threadId) === eventKey) this.preparing.delete(task.threadId);
      });
  }

  /** Null when the run left no new decision and its background work goes on. */
  private async announcementOf(
    task: FollowedTask,
    thread: Thread,
    eventKey: string,
  ): Promise<Announcement | null> {
    const state = awarenessOf(thread);
    // eventKeyOf gave a key, so there is something to announce.
    if (state === null) throw new Error("Nothing to announce.");
    const toldDecisions = openDecisions(this.options.registry, thread);
    // A failure is told at once, by its cause, without waiting for a summary.
    const summary =
      state === "completed" || state === "running"
        ? await this.options.summaries.summaryOf(thread, eventKey)
        : null;
    const decisions =
      summary?.decisions.filter((decision) => !toldDecisions.includes(decision)) ?? [];
    if (state === "running" && decisions.length === 0) return null;
    return {
      threadId: task.threadId,
      eventKey,
      state: state === "running" || decisions.length > 0 ? "waiting_for_input" : state,
      decisions,
      spokenName: task.spokenName,
      project: this.options.shell()?.projects.get(thread.projectId)?.title ?? null,
      summary: summary?.short ?? null,
      error: thread.lastError,
      request: await this.requestOf(thread),
    };
  }

  /** Null also when T3 cannot give it: that the task waits is still news. */
  private async requestOf(thread: Thread): Promise<AgentRequest | null> {
    const pending = thread.pendingRequest;
    if (pending === null || pending.userOnly) return null;
    return this.options.backend.readRequest(thread.id, pending.id).catch(() => null);
  }

  private followed(threadId: string): FollowedTask | undefined {
    return this.options.registry.followedTasks().find((task) => task.threadId === threadId);
  }
}
