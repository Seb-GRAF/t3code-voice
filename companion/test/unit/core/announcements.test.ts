// Seam 1: spoken announcements for followed tasks, through the core. T3 events feed a shell
// state, a fake clock drives the 5 s settle and the quiet gaps, and fake ports record what is
// spoken, pushed and summarized.

import assert from "node:assert/strict";
import { describe, test } from "node:test";
import { AnnouncementQueue } from "../../../src/core/announcementQueue.ts";
import { TaskWatcher } from "../../../src/core/announcements.ts";
import { DecisionAnswers } from "../../../src/core/decisionAnswers.ts";
import { ShellState } from "../../../src/core/shellState.ts";
import { TaskSummaries } from "../../../src/core/taskSummaries.ts";
import { ThreadLauncher } from "../../../src/core/threadLauncher.ts";
import { VoiceSessionManager } from "../../../src/core/voiceSessions.ts";
import { VoiceTasks } from "../../../src/core/voiceTasks.ts";
import { DEFAULT_SESSION_LIMITS } from "../../../src/ports/configStore.ts";
import type { Thread } from "../../../src/ports/t3Backend.ts";
import type { FollowedTask } from "../../../src/ports/taskRegistry.ts";
import { backgroundTask, followedTask, project, thread } from "../builders.ts";
import {
  FakeClock,
  FakePushSender,
  FakeSummarizer,
  FakeT3Backend,
  FakeVoiceEngine,
  InMemoryTaskRegistry,
  settle,
} from "../fakePorts.ts";

const RUNNING = thread("t1", { status: "running", latestRunId: "run-1" });
const NOBODYS = { ...RUNNING, title: "Page offre totem" };

function setup({
  followed = [followedTask("t1", { spokenName: "tests Reviews" })] as FollowedTask[],
  threads = [RUNNING] as Thread[],
  registry = new InMemoryTaskRegistry(),
  clock = new FakeClock(),
} = {}) {
  if (registry.tasks.length === 0) registry.tasks = [...followed];
  const backend = new FakeT3Backend();
  backend.messages.set("t1", [
    { role: "user", text: "Corrige les tests", runId: "run-1", createdAt: "2026-10-26T10:00:00Z" },
    {
      role: "assistant",
      text: "J'ai corrigé les tests.",
      runId: "run-1",
      createdAt: "2026-10-26T10:05:00Z",
    },
  ]);
  const summarizer = new FakeSummarizer();
  const push = new FakePushSender();
  const logs: string[] = [];
  const log = (line: string) => logs.push(line);
  const state = new ShellState();
  state.apply({ type: "snapshot", sequence: 1, projects: [project("p1", "Joombo")], threads });
  let connected = true;
  const shell = () => (connected ? state : null);
  const queue = new AnnouncementQueue({ registry, shell, push, focus: () => {}, clock, log });
  const summaries = new TaskSummaries({
    backend,
    summarizer,
    registry,
    onSaved: () => {},
    clock,
    log,
  });
  const watcher = new TaskWatcher({ backend, registry, shell, summaries, queue, clock, log });
  const engine = new FakeVoiceEngine();
  const tasks = new VoiceTasks({
    backend,
    registry,
    shell,
    summaries,
    launcher: new ThreadLauncher({ backend, clock, newId: () => "id" }),
    decisionAnswers: new DecisionAnswers(registry),
    focus: () => {},
    onRequestRead: () => {},
    clock,
    newId: () => "id",
    log,
  });
  const sessions = new VoiceSessionManager({
    engine,
    shell,
    tasks,
    announcements: queue,
    isRevoked: async () => false,
    registry: registry,
    limits: DEFAULT_SESSION_LIMITS,
    clock,
    log,
  });
  let sequence = 1;
  /** T3 reports a change of the thread, and the watcher looks at it. */
  const update = (id: string, fields: Partial<Thread>) => {
    const current = state.threads.get(id) ?? thread(id);
    sequence++;
    state.apply({ type: "thread.updated", sequence, thread: { ...current, ...fields } });
    watcher.check();
  };
  /** Opens a voice session on a device in Paris and returns it. */
  const open = async (deviceId = "d1") => {
    await sessions.open(deviceId, { sdpOffer: "v=0", timeZone: "Europe/Paris" });
    return engine.last;
  };
  /** Moves time forward and lets the summaries and pushes finish. */
  const wait = async (ms: number) => {
    clock.advance(ms);
    await settle();
  };
  return {
    backend,
    summarizer,
    push,
    logs,
    registry,
    state,
    clock,
    queue,
    watcher,
    engine,
    sessions,
    update,
    open,
    wait,
    disconnect: () => {
      connected = false;
    },
    reconnect: (threadsNow: Thread[]) => {
      connected = true;
      sequence++;
      state.apply({
        type: "snapshot",
        sequence,
        projects: [project("p1", "Joombo")],
        threads: threadsNow,
      });
      watcher.check();
    },
  };
}

const UNREAD =
  "«tests Reviews» a fini, mais je n'ai pas pu lire sa réponse. Regarde-la dans l'app.";
const FINISHED = "«tests Reviews», c'est plié : Résumé de : J'ai corrigé les tests.";

describe("a followed task that completes", () => {
  test("is announced with its summary once it stayed completed for 5 seconds", async () => {
    const { open, update, wait, summarizer } = setup();
    const session = await open();

    update("t1", { status: "completed" });
    await wait(4_999);
    assert.deepEqual(session.spoken, []);
    await wait(1);

    assert.deepEqual(session.spoken, [FINISHED]);
    assert.deepEqual(summarizer.requests, [
      {
        request: "Corrige les tests",
        openDecisions: [],
        output: "J'ai corrigé les tests.",
        waitsForAction: false,
      },
    ]);
  });

  test("is not announced when the agent continues within 5 seconds", async () => {
    const { open, update, wait, summarizer } = setup();
    const session = await open();

    update("t1", { status: "completed" });
    await wait(3_000);
    update("t1", { status: "running", latestRunId: "run-2" });
    await wait(10_000);

    assert.deepEqual(session.spoken, []);
    assert.deepEqual(summarizer.requests, []);
  });

  test("a queued follow-up that starts cancels it too", async () => {
    const { open, update, wait } = setup();
    const session = await open();

    update("t1", { status: "completed" });
    await wait(2_000);
    update("t1", { status: "queued" });
    await wait(10_000);

    assert.deepEqual(session.spoken, []);
  });

  test("the run that follows is announced when it completes in turn", async () => {
    const { open, update, wait, backend } = setup();
    const session = await open();
    backend.messages.set("t1", [
      { role: "assistant", text: "Tout est fait.", runId: "run-2", createdAt: "2026-10-26T11:00Z" },
    ]);

    update("t1", { status: "completed" });
    await wait(1_000);
    update("t1", { status: "running", latestRunId: "run-2" });
    await wait(1_000);
    update("t1", { status: "completed" });
    await wait(5_000);

    assert.deepEqual(session.spoken, ["«tests Reviews», c'est plié : Résumé de : Tout est fait."]);
  });

  test("a run that only captures its checkpoint is still running, not waiting for the user", async () => {
    const { open, update, wait } = setup();
    const session = await open();

    update("t1", { status: "waiting" });
    await wait(10_000);

    assert.deepEqual(session.spoken, []);
  });

  test("background work that wakes the agent holds the announcement", async () => {
    const { open, update, wait, summarizer } = setup();
    const session = await open();

    update("t1", { status: "completed", backgroundTasks: [backgroundTask("subagent")] });
    await wait(10_000);
    update("t1", { title: "Tests" });
    await wait(10_000);
    assert.deepEqual(session.spoken, []);
    assert.equal(summarizer.requests.length, 1);
    update("t1", { backgroundTasks: [] });
    await wait(5_000);

    assert.deepEqual(session.spoken, [FINISHED]);
  });

  test("without a summary, the announcement says the task ended and sends the user to its answer", async () => {
    const { open, update, wait, summarizer } = setup();
    const session = await open();
    summarizer.failNext = true;

    update("t1", { status: "completed" });
    await wait(5_000);

    assert.deepEqual(session.spoken, [UNREAD]);
  });

  test("a summary that takes more than 30 seconds is given up", async () => {
    const { open, update, wait, summarizer } = setup();
    const session = await open();
    summarizer.gate = new Promise(() => {});

    update("t1", { status: "completed" });
    await wait(5_000);
    await wait(29_999);
    assert.deepEqual(session.spoken, []);
    await wait(1);

    assert.deepEqual(session.spoken, [UNREAD]);
  });

  test("a thread T3 cannot read is announced without a summary", async () => {
    const { open, update, wait, backend } = setup();
    const session = await open();
    backend.failNextCommand = "read";

    update("t1", { status: "completed" });
    await wait(5_000);

    assert.deepEqual(session.spoken, [UNREAD]);
  });
});

describe("a run that leaves decisions to the user", () => {
  const ASKS = [
    "Le footer garde les anciennes couleurs. Tu veux qu'il le refasse ?",
    "La branche est prête. On merge ?",
  ];

  test("is announced with its first question; the voice model has them all", async () => {
    const { open, update, wait, summarizer } = setup();
    summarizer.decisions = ASKS;
    const session = await open();

    update("t1", { status: "completed" });
    await wait(5_000);

    assert.deepEqual(session.spoken, [
      `«tests Reviews». 2 questions pour toi. La première : ${ASKS[0]}`,
    ]);
    assert.match(
      session.taskUpdates.at(-1) ?? "",
      /«Thread t1» sur Joombo : attend une réponse de l'utilisateur\. Bilan : fait\. Ses questions, dans l'ordre : 1\) Le footer .* 2\) La branche est prête\. On merge \?/,
    );
  });

  test("is announced once, even while its background work goes on", async () => {
    const { open, update, wait, summarizer } = setup();
    summarizer.decisions = ASKS.slice(1);
    const session = await open();

    update("t1", { status: "completed", backgroundTasks: [backgroundTask("subagent")] });
    await wait(5_000);
    update("t1", { backgroundTasks: [] });
    await wait(10_000);

    assert.deepEqual(session.spoken, [`«tests Reviews». À toi : ${ASKS[1]}`]);
  });

  test("what the user must do themselves is told when the run ends, though T3 has no request to show", async () => {
    const { open, update, wait, summarizer } = setup();
    summarizer.decisions = ["Déverrouille ton iPhone près du Mac."];
    const session = await open();

    update("t1", {
      status: "completed",
      backgroundTasks: [backgroundTask("command", { needsUserAction: true })],
    });
    await wait(5_000);

    assert.equal(summarizer.requests[0]?.waitsForAction, true);
    assert.deepEqual(session.spoken, [
      "«tests Reviews». À toi : Déverrouille ton iPhone près du Mac.",
    ]);
    assert.match(
      session.taskUpdates.at(-1) ?? "",
      /Ses questions, dans l'ordre : 1\) Déverrouille/,
    );
  });

  test("is pushed as waiting for the user when no session is open", async () => {
    const { update, wait, summarizer, push } = setup();
    summarizer.decisions = ASKS;

    update("t1", { status: "completed" });
    await wait(5_000);

    assert.equal(push.sent[0]?.state, "waiting_for_input");
  });

  test("a run the user did not start keeps them open, without asking them again", async () => {
    const { open, update, wait, summarizer, backend } = setup();
    const session = await open();
    summarizer.decisions = ASKS;
    update("t1", { status: "completed" });
    await wait(5_000);
    summarizer.decisions = [];
    backend.messages.get("t1")?.push(
      {
        role: "system",
        text: "Delegated task completed",
        runId: "run-2",
        createdAt: "2026-10-26T10:06:00Z",
      },
      {
        role: "assistant",
        text: "Le sous-agent a fini.",
        runId: "run-2",
        createdAt: "2026-10-26T10:07:00Z",
      },
    );
    update("t1", { status: "completed", latestRunId: "run-2" });
    await wait(5_000);

    assert.deepEqual(summarizer.requests.at(-1), {
      request: "Corrige les tests",
      openDecisions: ASKS,
      output: "Le sous-agent a fini.",
      waitsForAction: false,
    });
    assert.equal(
      session.spoken.at(-1),
      "«tests Reviews», c'est plié : Résumé de : Le sous-agent a fini.",
    );
    assert.match(session.taskUpdates.at(-1) ?? "", /Ses questions, dans l'ordre : 1\) Le footer/);
  });
});

describe("an announcement that is no longer true", () => {
  test("a completion whose summary arrives after the run went on is never told", async () => {
    const { open, update, wait, summarizer } = setup();
    const session = await open();
    let release = () => {};
    summarizer.gate = new Promise((resolve) => {
      release = resolve;
    });

    update("t1", { status: "completed" });
    await wait(5_000);
    update("t1", {
      status: "running",
      latestRunId: "run-2",
      pendingRequest: { id: "r2", kind: "command", userOnly: false },
    });
    await wait(0);
    release();
    await wait(0);
    update("t1", { updatedAt: "2026-10-26T10:10:00.000Z" });
    await wait(10_000);

    assert.deepEqual(session.spoken, ["«tests Reviews» demande une autorisation, à voir dans T3."]);
  });

  test("an announcement waiting for a gap is dropped when its event is over", async () => {
    const { open, update, wait } = setup();
    const session = await open();

    session.emit({ type: "speech", speaker: "user", text: "Bonjour" });
    update("t1", { pendingRequest: { id: "r1", kind: "user_input", userOnly: false } });
    await wait(500);
    // Answered in the T3 app before the user stopped talking.
    update("t1", { pendingRequest: null });
    await wait(10_000);

    assert.deepEqual(session.spoken, []);
  });
});

describe("a followed task that fails or needs the user", () => {
  test("a failure is announced at once, with its cause and when the run can resume", async () => {
    const { open, update, wait } = setup();
    const session = await open();

    update("t1", {
      status: "failed",
      lastError: {
        message: "Usage limit reached",
        failureClass: "usage_limit",
        resumesAt: "2026-10-26T15:00:00.000Z",
        autoResume: false,
      },
    });
    await wait(0);

    // The device is in Paris, one hour ahead of UTC on that day.
    assert.deepEqual(session.spoken, [
      "«tests Reviews» a échoué : limite d'utilisation atteinte. Elle pourra reprendre à 16 h 00.",
    ]);
  });

  test("a failure is told by its cause: no summary is made", async () => {
    const { open, update, wait, summarizer } = setup();
    await open();

    update("t1", { status: "failed" });
    await wait(0);

    assert.deepEqual(summarizer.requests, []);
  });

  test("a summary that lands while T3 is away is kept all the same", async () => {
    const { open, update, wait, summarizer, registry, disconnect } = setup();
    await open();
    let release = () => {};
    summarizer.nextGates.push(
      new Promise((resolve) => {
        release = resolve;
      }),
    );

    update("t1", { status: "completed" });
    await wait(5_000);
    disconnect();
    release();
    await wait(0);

    assert.deepEqual(registry.summaryOf("t1", "completed:run-1"), {
      short: "Résumé de : J'ai corrigé les tests.",
      result: "fait",
      decisions: [],
    });
  });

  test("a run T3 resumes by itself, on another day, says so", async () => {
    const { open, update, wait } = setup();
    const session = await open();

    update("t1", {
      status: "failed",
      lastError: {
        message: "Usage limit reached",
        failureClass: "usage_limit",
        resumesAt: "2026-10-27T08:30:00.000Z",
        autoResume: true,
      },
    });
    await wait(0);

    assert.deepEqual(session.spoken, [
      "«tests Reviews» a échoué : limite d'utilisation atteinte. Elle reprendra toute seule le 27 octobre à 09 h 30.",
    ]);
  });

  test("a failure with no known cause says so plainly", async () => {
    const { open, update, wait } = setup();
    const session = await open();

    update("t1", { status: "failed", lastError: null });
    await wait(0);

    assert.deepEqual(session.spoken, ["«tests Reviews» a échoué : erreur inconnue."]);
  });

  test("a question and a permission request are announced at once", async () => {
    const { open, update, wait } = setup();
    const session = await open();

    update("t1", { pendingRequest: { id: "r1", kind: "user_input", userOnly: false } });
    await wait(0);
    update("t1", { pendingRequest: null });
    update("t1", { pendingRequest: { id: "r2", kind: "command", userOnly: false } });
    await wait(3_000);

    assert.deepEqual(session.spoken, [
      "«tests Reviews» attend quelque chose de toi, à voir dans T3.",
      "«tests Reviews» demande une autorisation, à voir dans T3.",
    ]);
  });

  test("a thread the user did not start by voice is followed at its first news", async () => {
    const { open, update, wait, watcher, registry } = setup({ followed: [], threads: [NOBODYS] });
    watcher.check();
    const session = await open();

    update("t1", { status: "completed" });
    await wait(5_000);

    assert.deepEqual(session.spoken, [
      "«Page offre totem», c'est plié : Résumé de : J'ai corrigé les tests.",
    ]);
    assert.equal(registry.followedTasks()[0]?.spokenName, "Page offre totem");
  });

  test("what already happened when the companion started is no news", async () => {
    const done = { ...NOBODYS, status: "completed" };
    const { open, update, wait, watcher, registry } = setup({ followed: [], threads: [done] });
    watcher.check();
    const session = await open();

    update("t1", { title: "Autre titre" });
    await wait(5_000);

    assert.deepEqual(session.spoken, []);
    assert.deepEqual(registry.followedTasks(), []);
  });

  test("a thread the user silenced is never announced", async () => {
    const { open, update, wait, watcher, registry } = setup({ followed: [], threads: [NOBODYS] });
    registry.silence("t1");
    watcher.check();
    const session = await open();

    update("t1", { status: "completed" });
    await wait(5_000);

    assert.deepEqual(session.spoken, []);
  });

  test("a followed thread that is archived gives its name back", async () => {
    const { update, registry } = setup();

    update("t1", { archived: true });

    assert.deepEqual(registry.followedTasks(), []);
  });

  test("an agent's question is read aloud with its options", async () => {
    const { backend, open, update, wait } = setup();
    backend.requests.set("r1", {
      type: "questions",
      questions: [
        {
          id: "q1",
          text: "Quelle base ?",
          options: [
            { label: "Postgres", value: "pg" },
            { label: "SQLite", value: "sqlite" },
          ],
          multiSelect: false,
          allowsFreeAnswer: true,
        },
      ],
    });
    const session = await open();

    update("t1", { pendingRequest: { id: "r1", kind: "user_input", userOnly: false } });
    await wait(3_000);

    assert.deepEqual(session.spoken, [
      "«tests Reviews» te demande : Quelle base ? Au choix : Postgres ou SQLite.",
    ]);
  });

  test("a task unfollowed while its completion settles is not announced", async () => {
    const { open, update, wait, registry } = setup();
    const session = await open();

    update("t1", { status: "completed" });
    await wait(1_000);
    registry.unfollow("t1");
    update("t1", { updatedAt: "2026-10-26T10:01:00.000Z" });
    await wait(10_000);

    assert.deepEqual(session.spoken, []);
  });
});

describe("each event is announced once", () => {
  test("the same event seen again after a reconnect is not announced again", async () => {
    const { open, update, wait, disconnect, reconnect, state } = setup();
    const session = await open();
    update("t1", { status: "failed" });
    await wait(5_000);

    disconnect();
    reconnect([...state.threads.values()]);
    await wait(10_000);

    assert.equal(session.spoken.length, 1);
  });

  test("a completion that was settling when T3 dropped is announced once T3 is back", async () => {
    const { open, update, wait, disconnect, reconnect, state } = setup();
    const session = await open();
    update("t1", { status: "completed" });
    await wait(2_000);

    disconnect();
    await wait(10_000);
    assert.deepEqual(session.spoken, []);
    reconnect([...state.threads.values()]);
    await wait(5_000);

    assert.deepEqual(session.spoken, [FINISHED]);
  });

  test("after a restart, an event already announced is not told again", async () => {
    const registry = new InMemoryTaskRegistry();
    const first = setup({ registry });
    const session = await first.open();
    first.update("t1", { status: "failed" });
    await first.wait(0);
    assert.equal(session.spoken.length, 1);

    // A new companion process: same database, fresh snapshot from T3.
    const second = setup({ registry, threads: [...first.state.threads.values()] });
    const again = await second.open();
    second.watcher.check();
    await second.wait(10_000);

    assert.deepEqual(again.spoken, []);
  });

  test("after a restart, an event that happened while the companion was down is announced", async () => {
    const registry = new InMemoryTaskRegistry();
    registry.tasks = [
      followedTask("t1", {
        spokenName: "tests Reviews",
        lastAnnouncedState: "waiting_for_input",
        lastEventKey: "waiting_for_input:r1",
      }),
    ];
    const done = thread("t1", { status: "completed", latestRunId: "run-1" });
    const { open, watcher, wait } = setup({ registry, threads: [done] });
    const session = await open();

    watcher.check();
    await wait(5_000);

    assert.deepEqual(session.spoken, [FINISHED]);
  });

  test("an announcement is recorded in the registry once spoken", async () => {
    const { open, update, wait, registry } = setup();
    await open();

    update("t1", { status: "completed" });
    await wait(5_000);

    const [task] = registry.followedTasks();
    assert.equal(task?.lastAnnouncedState, "completed");
    assert.equal(task?.lastEventKey, "completed:run-1");
  });

  test("following a thread that already finished does not announce its past", async () => {
    const done = thread("t2", { title: "Page offre", status: "completed", latestRunId: "r" });
    const { open, wait, engine, watcher } = setup({ followed: [], threads: [RUNNING, done] });
    const session = await open();

    session.emit({
      type: "tool_call",
      callId: "c1",
      name: "follow_thread",
      arguments: { task: "Page offre", spoken_name: "page offre" },
    });
    await settle();
    watcher.check();
    await wait(10_000);

    assert.deepEqual(engine.last.toolResults[0]?.result, {
      status: "followed",
      task: "page offre",
      project: "Joombo",
      state: "completed",
    });
    assert.deepEqual(session.spoken, []);
  });
});

describe("when the companion stops", () => {
  test("a completion settling, or one T3 reports afterwards, is never announced", async () => {
    const { open, update, wait, watcher } = setup({
      followed: [
        followedTask("t1", { spokenName: "tests Reviews" }),
        followedTask("t2", { spokenName: "page offre" }),
      ],
      threads: [RUNNING, thread("t2", { status: "running" })],
    });
    const session = await open();
    update("t1", { status: "completed" });

    watcher.stop();
    update("t2", { status: "completed" });
    await wait(10_000);

    assert.deepEqual(session.spoken, []);
  });
});

describe("speaking at the next gap", () => {
  test("an announcement waits while the user speaks, then 2 quiet seconds", async () => {
    const { open, update, wait } = setup();
    const session = await open();

    session.emit({ type: "speech", speaker: "user", text: "Bonjour" });
    update("t1", { status: "failed" });
    await wait(1_500);
    session.emit({ type: "speech", speaker: "user", text: "Bonjour" });
    await wait(1_999);
    assert.deepEqual(session.spoken, []);
    await wait(1);

    assert.equal(session.spoken.length, 1);
  });

  test("an announcement waits while the assistant speaks", async () => {
    const { open, update, wait } = setup();
    const session = await open();

    session.emit({ type: "speech", speaker: "assistant" });
    update("t1", { status: "failed" });
    await wait(1_000);
    assert.deepEqual(session.spoken, []);
    await wait(1_000);

    assert.equal(session.spoken.length, 1);
  });

  test("an announcement waits for a tool call to be answered, then for the read-back", async () => {
    const { open, update, wait, summarizer } = setup({
      threads: [thread("t1", { status: "completed", latestRunId: "run-1" })],
      followed: [followedTask("t1", { spokenName: "tests Reviews" })],
    });
    const session = await open();
    let release = () => {};
    summarizer.gate = new Promise((resolve) => {
      release = resolve;
    });
    session.emit({
      type: "tool_call",
      callId: "c1",
      name: "summarize_thread",
      arguments: { task: "tests Reviews" },
    });
    await settle();

    update("t1", { pendingRequest: { id: "r1", kind: "command", userOnly: false } });
    await wait(10_000);
    assert.deepEqual(session.spoken, []);
    release();
    await settle();
    assert.equal(session.toolResults.length, 1);
    await wait(1_999);
    assert.deepEqual(session.spoken, []);
    await wait(1);

    assert.deepEqual(session.spoken, ["«tests Reviews» demande une autorisation, à voir dans T3."]);
  });

  test("an announcement waits while a confirmation question waits for its answer", async () => {
    const { open, update, wait } = setup();
    const session = await open();
    session.emit({
      type: "tool_call",
      callId: "ask",
      name: "interrupt_task",
      arguments: { task: "tests Reviews" },
    });
    await settle();
    const { confirmation } = (session.toolResults[0]?.result ?? {}) as { confirmation: string };

    update("t1", { status: "failed" });
    await wait(10_000);
    assert.deepEqual(session.spoken, []);
    session.emit({ type: "speech", speaker: "assistant" });
    await wait(1_000);
    session.emit({ type: "speech", speaker: "user", text: "oui" });
    session.emit({
      type: "tool_call",
      callId: "confirm",
      name: "interrupt_task",
      arguments: { task: "tests Reviews", confirmation },
    });
    await wait(1_000);
    assert.deepEqual(session.spoken, []);
    await wait(2_000);

    assert.equal(session.spoken.length, 1);
  });

  test("an announcement held by a question is spoken soon after the user says no", async () => {
    const { open, update, wait } = setup();
    const session = await open();
    session.emit({
      type: "tool_call",
      callId: "ask",
      name: "interrupt_task",
      arguments: { task: "tests Reviews" },
    });
    await settle();
    update("t1", { status: "failed" });
    session.emit({ type: "speech", speaker: "assistant" });
    await wait(1_000);

    session.emit({ type: "speech", speaker: "user", text: "non, laisse" });
    await wait(1_999);
    assert.deepEqual(session.spoken, []);
    await wait(1);

    assert.equal(session.spoken.length, 1);
  });

  test("an announcement held by a question nobody answers is spoken once it expires", async () => {
    const { open, update, wait } = setup();
    const session = await open();
    session.emit({
      type: "tool_call",
      callId: "ask",
      name: "interrupt_task",
      arguments: { task: "tests Reviews" },
    });
    await settle();
    update("t1", { status: "failed" });

    await wait(59_999);
    assert.deepEqual(session.spoken, []);
    await wait(1);

    assert.equal(session.spoken.length, 1);
  });

  test("announcements queued during speech are spoken together, in order", async () => {
    const { open, update, wait } = setup({
      followed: [
        followedTask("t1", { spokenName: "tests Reviews" }),
        followedTask("t2", { spokenName: "page offre" }),
      ],
      threads: [RUNNING, thread("t2", { status: "running" })],
    });
    const session = await open();

    session.emit({ type: "speech", speaker: "user", text: "Bonjour" });
    update("t2", { status: "failed" });
    update("t1", { pendingRequest: { id: "r1", kind: "user_input", userOnly: false } });
    await wait(0);
    assert.deepEqual(session.spoken, []);
    await wait(2_000);

    assert.deepEqual(session.spoken, [
      "«page offre» a échoué : erreur inconnue. «tests Reviews» attend quelque chose de toi, à voir dans T3.",
    ]);
  });

  test("a muted session still hears announcements", async () => {
    // Mute happens on the phone: the companion never holds announcements for it.
    const { open, update, wait } = setup();
    const session = await open();

    update("t1", { status: "failed" });
    await wait(0);

    assert.equal(session.spoken.length, 1);
  });

  test("a session is not at a gap while a confirmation question waits for its answer", () => {
    const clock = new FakeClock();
    const queue = new AnnouncementQueue({
      registry: new InMemoryTaskRegistry(),
      shell: () => null,
      push: new FakePushSender(),
      focus: () => {},
      clock,
      log: () => {},
    });
    queue.openSession("s1", { speak: () => {}, timeZone: "Europe/Paris" });
    clock.advance(2_000);
    assert.equal(queue.isQuiet("s1"), true);

    queue.questionOpen("s1", true);
    assert.equal(queue.isQuiet("s1"), false);

    queue.questionOpen("s1", false);
    assert.equal(queue.isQuiet("s1"), true);
  });
});

describe("after the user cut the assistant", () => {
  async function cutSession() {
    const context = setup();
    const { engine, sessions, wait } = context;
    const opened = await sessions.open("d1", { sdpOffer: "v=0", timeZone: "Europe/Paris" });
    assert.equal(opened.status, "opened");
    const cut = () => sessions.handleEvent("d1", opened.sessionId, "cut");
    await wait(2_000);
    return { ...context, cut, session: engine.last };
  }

  test("an announcement waits until they spoke; a noise is not a word", async () => {
    const { session, cut, update, wait } = await cutSession();

    cut();
    update("t1", { status: "failed" });
    session.emit({ type: "speech", speaker: "assistant" });
    session.emit({ type: "speech", speaker: "user", text: " " });
    await wait(10_000);
    assert.deepEqual(session.spoken, []);

    session.emit({ type: "speech", speaker: "user", text: " Attends" });
    await wait(1_999);
    assert.deepEqual(session.spoken, []);
    await wait(1);
    assert.equal(session.spoken.length, 1);
  });

  test("an announcement is spoken after 15 s when they say nothing", async () => {
    const { session, cut, update, wait } = await cutSession();

    cut();
    update("t1", { status: "failed" });
    await wait(14_999);
    assert.deepEqual(session.spoken, []);
    await wait(1);

    assert.equal(session.spoken.length, 1);
  });

  test("the announcement they cut is not told again to a call that comes back", async () => {
    const { session, engine, sessions, cut, update, wait } = await cutSession();
    update("t1", { status: "failed" });
    await wait(1_000);
    assert.equal(session.spoken.length, 1);

    cut();
    const back = await sessions.open("d1", { sdpOffer: "v=0", timeZone: "Europe/Paris" });
    assert.equal(back.status, "opened");
    sessions.handleReconnected("d1", back.sessionId, 30);

    assert.deepEqual(engine.last.spoken, [
      "Me revoilà ! La connexion a sauté, et j'ai perdu le fil de la discussion.",
    ]);
  });
});

describe("when a phone lost its call and is back", () => {
  test("it hears again the news told since the loss, when it is still true", async () => {
    const { open, update, wait, watcher, sessions, engine } = setup({
      threads: [RUNNING, thread("t2", { status: "running" }), thread("t3", { status: "running" })],
    });
    watcher.check();
    const lost = await open();
    update("t2", { status: "failed" });
    await wait(0);
    await wait(60_000);
    // The call drops here: the session speaks to nobody.
    update("t1", { status: "failed" });
    await wait(5_000);
    update("t3", { status: "failed" });
    await wait(5_000);
    assert.equal(lost.spoken.length, 3);
    update("t3", { status: "running", latestRunId: "run-2" });

    const back = await sessions.open("d1", { sdpOffer: "v=0", timeZone: "Europe/Paris" });
    assert.equal(back.status, "opened");
    sessions.handleReconnected("d1", back.sessionId, 30);

    assert.deepEqual(engine.last.spoken, [
      "Me revoilà ! La connexion a sauté, et j'ai perdu le fil de la discussion. «tests Reviews» a échoué : erreur inconnue.",
    ]);
    assert.equal(lost.closed, true);
  });
});

describe("with the completed tasks off", () => {
  const CHOICE = { announceFinished: false, newThreadModel: null };

  async function openQuiet() {
    const run = setup({
      followed: [
        followedTask("t1", { spokenName: "tests Reviews" }),
        followedTask("t2", { spokenName: "page totem" }),
      ],
      threads: [RUNNING, thread("t2", { status: "running", latestRunId: "run-2" })],
    });
    const opened = await run.sessions.open("d1", { sdpOffer: "v=0", timeZone: "Europe/Paris" });
    assert.equal(opened.status, "opened");
    const choose = (announceFinished: boolean) =>
      run.sessions.setPreferences("d1", opened.sessionId, { ...CHOICE, announceFinished });
    choose(false);
    run.update("t1", { status: "completed" });
    await run.wait(5_000);
    return { ...run, session: run.engine.last, choose };
  }

  test("only what waits for the user and the failures are spoken", async () => {
    const { session, update, wait } = await openQuiet();
    assert.deepEqual(session.spoken, []);

    update("t2", { status: "failed" });
    await wait(0);

    assert.equal(session.spoken.length, 1);
    assert.match(session.spoken[0] ?? "", /page totem/);
  });

  test("the news kept back is spoken once they are on again", async () => {
    const { session, choose } = await openQuiet();

    choose(true);

    assert.deepEqual(session.spoken, [FINISHED]);
  });

  test("the news kept back stays so in the session that replaces a lost one", async () => {
    const { sessions, engine, wait } = await openQuiet();

    const again = await sessions.open("d1", { sdpOffer: "v=0", timeZone: "Europe/Paris" });
    assert.equal(again.status, "opened");
    sessions.setPreferences("d1", again.sessionId, CHOICE);
    await wait(0);
    sessions.handleReconnected("d1", again.sessionId, 20);

    assert.deepEqual(engine.last.spoken, [
      "Me revoilà ! La connexion a sauté, et j'ai perdu le fil de la discussion.",
    ]);
  });
});

describe("when no voice session can speak", () => {
  test("with no session open, the announcement is pushed at once and recorded", async () => {
    const { update, wait, push, registry } = setup();

    update("t1", { status: "failed" });
    await wait(0);

    assert.deepEqual(push.sent, [
      { threadId: "t1", spokenName: "tests Reviews", project: "Joombo", state: "failed" },
    ]);
    assert.equal(registry.followedTasks()[0]?.lastEventKey, "failed:run-1");
  });

  test("a completed task is recorded without an alert", async () => {
    const { update, wait, push, registry } = setup();

    update("t1", { status: "completed" });
    await wait(5_000);

    assert.deepEqual(push.sent, []);
    assert.equal(registry.followedTasks()[0]?.lastEventKey, "completed:run-1");
  });

  test("a pushed announcement is not spoken in a session opened later", async () => {
    const { update, wait, push, open } = setup();
    update("t1", { status: "failed" });
    await wait(0);

    const session = await open();
    await wait(10_000);

    assert.equal(push.sent.length, 1);
    assert.deepEqual(session.spoken, []);
  });

  test("a session that ends with announcements still waiting pushes them", async () => {
    const { open, update, wait, push } = setup();
    const session = await open();
    session.emit({ type: "speech", speaker: "user", text: "Bonjour" });
    update("t1", { status: "failed" });
    await wait(500);

    session.emit({ type: "closed", reason: "closed" });
    await wait(10_000);

    assert.deepEqual(session.spoken, []);
    assert.deepEqual(push.sent, [
      { threadId: "t1", spokenName: "tests Reviews", project: "Joombo", state: "failed" },
    ]);
  });

  test("during a pause nothing is pushed; after it, only what is still true", async () => {
    const { update, wait, push, queue, clock } = setup();
    queue.pauseAlerts(clock.now() + 60 * 60_000);
    update("t1", { status: "failed" });
    update("t2", { status: "failed" });
    await wait(30 * 60_000);
    update("t2", { status: "running", latestRunId: "run-2" });
    await wait(29 * 60_000);
    assert.deepEqual(push.sent, []);

    await wait(60_000);

    assert.deepEqual(
      push.sent.map(({ threadId }) => threadId),
      ["t1"],
    );
  });

  test("a pause ended early pushes at once, and a call during a pause leaves nothing to push", async () => {
    const { update, wait, push, queue, clock, open } = setup();
    queue.pauseAlerts(clock.now() + 60 * 60_000);
    update("t1", { status: "failed" });
    await wait(0);
    queue.pauseAlerts(clock.now());
    await wait(0);
    assert.equal(push.sent.length, 1);

    queue.pauseAlerts(clock.now() + 60 * 60_000);
    update("t2", { status: "failed" });
    await wait(0);
    const session = await open();
    session.emit({ type: "speech", speaker: "user", text: "Bonjour" });
    session.emit({ type: "closed", reason: "closed" });
    await wait(60 * 60_000);

    assert.equal(push.sent.length, 1);
  });

  test("a call that never connects during a pause does not hide what the pause holds", async () => {
    const { update, wait, push, queue, clock, open } = setup();
    queue.pauseAlerts(clock.now() + 60 * 60_000);
    update("t1", { status: "failed" });
    await wait(0);

    (await open()).emit({ type: "closed", reason: "failed" });
    await wait(59 * 60_000);
    assert.deepEqual(push.sent, []);
    await wait(60_000);

    assert.equal(push.sent.length, 1);
  });

  test("a push that fails is logged, without the task's name", async () => {
    const { update, wait, push, logs } = setup();
    push.failNext = true;

    update("t1", { status: "failed" });
    await wait(0);

    assert.ok(logs.some((line) => /could not push/.test(line)));
    assert.ok(logs.every((line) => !line.includes("tests Reviews")));
  });
});
