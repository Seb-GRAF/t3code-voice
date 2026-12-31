// Faults found by trying to break the companion.

import assert from "node:assert/strict";
import { describe, test } from "node:test";
import { AnnouncementQueue } from "../../src/core/announcementQueue.ts";
import { TaskWatcher } from "../../src/core/announcements.ts";
import { DecisionAnswers } from "../../src/core/decisionAnswers.ts";
import { ShellState } from "../../src/core/shellState.ts";
import { TaskSummaries } from "../../src/core/taskSummaries.ts";
import { ThreadLauncher } from "../../src/core/threadLauncher.ts";
import { VoiceSessionManager } from "../../src/core/voiceSessions.ts";
import { VoiceTasks } from "../../src/core/voiceTasks.ts";
import type { CallProblem } from "../../src/ports/apiServer.ts";
import { DEFAULT_SESSION_LIMITS } from "../../src/ports/configStore.ts";
import type { AgentRequest, Thread } from "../../src/ports/t3Backend.ts";
import { project, provider, providerModel, thread } from "./builders.ts";
import {
  FakeClock,
  FakePlanQuota,
  FakePushSender,
  FakeSummarizer,
  FakeT3Backend,
  FakeVoiceEngine,
  InMemoryTaskRegistry,
  planQuota,
  settle,
} from "./fakePorts.ts";

const RUNNING = thread("t1", { title: "Checkout", status: "running", latestRunId: "run-1" });

/** The core as `serve` wires it, on Codex only, like a Mac without an OpenAI key. */
function setup(threads: Thread[] = [], t3AccessEndsAt: string | null = null) {
  const clock = new FakeClock();
  const registry = new InMemoryTaskRegistry();
  const backend = new FakeT3Backend();
  backend.config = {
    providers: [provider("codex", { models: [providerModel("gpt-6", "GPT-6")] })],
    defaultRuntimeMode: "full-access",
    defaultModel: { providerInstanceId: "codex", model: "gpt-6", options: [] },
  };
  const summarizer = new FakeSummarizer();
  const engine = new FakeVoiceEngine({ billing: "plan_quota" });
  const quota = new FakePlanQuota();
  const state = new ShellState();
  const shell = () => state;
  const log = () => {};
  const focus = () => {};
  let ids = 0;
  const newId = () => `id-${ids++}`;
  const launcher = new ThreadLauncher({ backend, clock, newId });
  const decisionAnswers = new DecisionAnswers(registry);
  const push = new FakePushSender();
  const queue = new AnnouncementQueue({ registry, shell, push, focus, clock, log });
  const summaries = new TaskSummaries({
    backend,
    summarizer,
    registry,
    onSaved: () => {},
    clock,
    log,
  });
  const watcher = new TaskWatcher({ backend, registry, shell, summaries, queue, clock, log });
  const sessions = new VoiceSessionManager({
    engine: null,
    plan: { engine, quota, minPercentLeft: 5 },
    shell,
    tasks: new VoiceTasks({
      backend,
      registry,
      shell,
      summaries,
      launcher,
      decisionAnswers,
      focus,
      onRequestRead: () => {},
      clock,
      newId,
      log,
    }),
    announcements: queue,
    registry,
    limits: DEFAULT_SESSION_LIMITS,
    isRevoked: async () => false,
    t3AccessEndsAt: async () => t3AccessEndsAt,
    clock,
    log,
  });
  const open = () => sessions.open("d1", { sdpOffer: "v=0", timeZone: "Europe/Paris" });
  let sequence = 1;
  state.apply({ type: "snapshot", sequence, projects: [project("p1", "Joombo")], threads });
  watcher.check();
  return {
    backend,
    clock,
    engine,
    push,
    quota,
    sessions,
    summarizer,
    update: (id: string, fields: Partial<Thread>) => {
      const current = state.threads.get(id) ?? thread(id);
      state.apply({
        type: "thread.updated",
        sequence: ++sequence,
        thread: { ...current, ...fields },
      });
      watcher.check();
    },
    open,
    /** A new call, up to its first words. */
    connect: async () => {
      const { sessionId } = (await open()) as { sessionId: string };
      sessions.handleEvent("d1", sessionId, "connected");
      await settle();
      return sessionId;
    },
    call: async (name: string, args: unknown) => {
      engine.last.emit({ type: "tool_call", callId: name, name, arguments: args });
      await settle();
      return engine.last.toolResults.at(-1)?.result;
    },
    wait: async (ms: number) => {
      clock.advance(ms);
      await settle();
    },
  };
}

describe("the plan's quota runs out", () => {
  test("during a call: the user hears it, and the phone can show it", async () => {
    const { engine, sessions, connect, wait } = setup();
    const id = await connect();

    engine.last.emit({ type: "request_failed", cause: "quota" });

    assert.equal(engine.last.spoken.at(-1), "Je n'ai plus de quota pour finir. Je coupe.");
    await wait(5_000);
    assert.equal(engine.last.closed, true);
    assert.deepEqual(sessions.problemOf("d1", id), { reason: "quota", backAt: null });
  });

  test("the user hears what was started before the request failed, and the call goes on", async () => {
    const { engine, connect, call, wait } = setup();
    await connect();
    await call("start_task", { project: "Joombo", prompt: "Corrige le panier" });

    engine.last.emit({ type: "request_failed", cause: "other" });

    assert.equal(
      engine.last.spoken.at(-1),
      "Bon, j'ai lancé «corrige panier». Codex n'a pas répondu, je n'ai pas pu finir.",
    );
    await wait(10_000);
    assert.equal(engine.last.closed, false);
  });

  test("before a call: the phone knows why none opens, and when the quota is back", async () => {
    const { quota, open } = setup();
    const refused = (problem: CallProblem) => ({ status: "unavailable", problem });

    quota.reading = planQuota(4, 40);
    assert.deepEqual(
      await open(),
      refused({ reason: "quota", backAt: "2026-10-26T15:00:00.000Z" }),
    );
    quota.reading = planQuota(0, 2, true);
    assert.deepEqual(
      await open(),
      refused({ reason: "quota", backAt: "2026-10-30T08:00:00.000Z" }),
    );
    quota.reading = "unreadable";
    quota.problem = "codex_login";
    assert.deepEqual(await open(), refused({ reason: "codex_login", backAt: null }));
  });

  test("during a summary: a run whose questions nobody read is not told as done", async () => {
    const { backend, engine, summarizer, update, open, wait } = setup([RUNNING]);
    backend.messages.set("t1", [
      { role: "user", text: "Corrige", runId: "run-1", createdAt: "2026-10-26T10:00:00Z" },
      {
        role: "assistant",
        text: "Je supprime l'ancienne table, ou je la garde ?",
        runId: "run-1",
        createdAt: "2026-10-26T10:05:00Z",
      },
    ]);
    summarizer.failNext = true;
    await open();

    update("t1", { status: "completed" });
    await wait(5_000);
    await wait(2_000);

    assert.doesNotMatch(engine.last.spoken.join(" "), /c'est plié/);
  });
});

describe("the call drops", () => {
  /** Goes through a drop of 20 s, and returns what the user hears when they are back. */
  async function reconnect({ sessions, engine, clock, open }: ReturnType<typeof setup>) {
    clock.advance(20_000);
    const again = await open();
    sessions.handleReconnected("d1", (again as { sessionId: string }).sessionId, 35);
    return engine.last.spoken;
  }

  test("the assistant says what it started just before, and can still cancel it", async () => {
    const run = setup();
    await run.open();
    await run.call("start_task", { project: "Joombo", prompt: "Corrige le panier" });

    assert.deepEqual(await reconnect(run), [
      "Me revoilà ! J'ai perdu le fil de la discussion. Juste avant, j'ai lancé «corrige panier».",
    ]);
    await run.wait(59_000);
    const cancelled = await run.call("cancel_last_action", {});
    assert.equal((cancelled as { status: string }).status, "cancelled");
  });

  test("the assistant says which thread it wrote to just before", async () => {
    const run = setup([RUNNING]);
    await run.open();
    await run.call("send_message", { task: "Checkout", message: "Ajoute un test" });

    assert.match(
      (await reconnect(run)).join(),
      /discussion\. Juste avant, j'ai écrit à «Checkout»\.$/,
    );
  });

  test("what the user heard long before the drop is not told again", async () => {
    const run = setup([RUNNING]);
    await run.open();
    await run.call("send_message", { task: "Checkout", message: "Ajoute un test" });
    await run.wait(60_000);

    assert.doesNotMatch((await reconnect(run)).join(), /Juste avant/);
  });

  test("the session that replaces it goes on with the same conversation", async () => {
    const { engine, sessions, open } = setup([RUNNING]);
    await open();
    for (const text of ["Où en est", " Checkout ?"]) {
      engine.last.emit({ type: "speech", speaker: "user", text });
    }
    engine.last.emit({ type: "speech", speaker: "assistant", text: "Les tests passent." });

    // The answer to the first try never reaches the phone.
    for (let tries = 0; tries < 2; tries++) {
      await sessions.open("d1", { sdpOffer: "v=0", timeZone: "Europe/Paris", resumes: true });
    }
    assert.deepEqual(engine.last.request.said, [
      { speaker: "user", text: "Où en est Checkout ?" },
      { speaker: "assistant", text: "Les tests passent." },
    ]);

    await open();
    assert.deepEqual(engine.last.request.said, []);
  });

  test("a request made before the drop is not done again until the user speaks", async () => {
    const { engine, sessions, open, call } = setup();
    await open();
    engine.last.emit({ type: "speech", speaker: "user", text: "Lance Claude sur Joombo" });
    await sessions.open("d1", { sdpOffer: "v=0", timeZone: "Europe/Paris", resumes: true });
    const start = () => call("start_task", { project: "Joombo", prompt: "Corrige le panier" });

    assert.equal(((await start()) as { status: string }).status, "not_sent");
    engine.last.emit({ type: "speech", speaker: "user", text: "Relance-le" });
    assert.equal(((await start()) as { status: string }).status, "started");
  });

  test("when the same session comes back, the user only hears what they missed", async () => {
    const { engine, sessions, open, update, wait } = setup([RUNNING]);
    const { sessionId } = (await open()) as { sessionId: string };
    sessions.handleRecovered("d1", sessionId, 8);
    assert.deepEqual(engine.last.spoken, []);

    update("t1", { status: "failed" });
    await wait(5_000);
    const [told] = engine.last.spoken;
    sessions.handleRecovered("d1", sessionId, 8);

    assert.deepEqual(engine.last.spoken, [told, told]);
  });

  test("after 5 minutes the user hears the last news, and how many others there are", async () => {
    const threads = ["t1", "t2", "t3"].map((id) => ({ ...RUNNING, id, title: `Page ${id}` }));
    const { engine, sessions, update, open, wait } = setup(threads);
    await open();
    for (const { id } of threads) {
      update(id, { status: "failed" });
      await wait(5_000);
    }
    await wait(285_000);

    const { sessionId } = (await open()) as { sessionId: string };
    sessions.handleReconnected("d1", sessionId, 315);

    assert.equal(
      engine.last.spoken.at(-1),
      "Me revoilà ! J'ai perdu le fil de la discussion. «Page t3» a échoué : erreur inconnue. Et 2 autres nouvelles, si tu les veux.",
    );
  });

  /** A phone call takes the sound, and a thread fails 5 s later. */
  async function pause() {
    const run = setup([RUNNING]);
    const sessionId = await run.connect();
    await run.wait(10_000);
    const [session, told] = [run.engine.last, run.engine.last.spoken.length];
    run.sessions.handleEvent("d1", sessionId, "paused");
    await run.wait(5_000);
    run.update("t1", { status: "failed" });
    await run.wait(5_000);
    assert.equal(session.paused, true);
    assert.equal(session.spoken.length, told);
    return { ...run, session, sessionId, news: () => session.spoken.slice(told) };
  }

  test("after a phone call the user declined, the same session tells the news that waited", async () => {
    const { sessions, session, sessionId, news, push, wait } = await pause();

    sessions.handleEvent("d1", sessionId, "resumed");
    await wait(2_000);

    assert.equal(session.paused, false);
    assert.deepEqual(news(), ["«checkout Joombo» a échoué : erreur inconnue."]);
    await wait(60_000);
    assert.equal(session.closed, false);
    assert.deepEqual(push.sent, []);
  });

  test("a phone call the user answered ends the session, and the news leaves as an alert", async () => {
    const { sessions, engine, session, push, open, wait } = await pause();

    await wait(20_000);
    assert.equal(session.closed, true);
    assert.equal(push.sent.length, 1);

    await wait(3 * 60_000);
    const back = (await open()) as { sessionId: string };
    sessions.handleReconnected("d1", back.sessionId, 225);
    assert.equal(
      engine.last.spoken.at(-1),
      "Me revoilà ! J'ai perdu le fil de la discussion. «checkout Joombo» a échoué : erreur inconnue.",
    );
  });

  /** A call that tells these failures one after the other. */
  async function hearFailures(count: number) {
    const threads = [1, 2, 3].map((n) => ({ ...RUNNING, id: `t${n}`, title: `Page ${n}` }));
    const run = setup(threads.slice(0, count));
    await run.connect();
    for (let n = 1; n <= count; n++) {
      update(run, `t${n}`, "failed");
      await run.wait(5_000);
    }
    const session = run.engine.last;
    assert.match(session.spoken.at(-1) ?? "", new RegExp(`Page ${count}» a échoué`));
    return { ...run, session, drop: () => session.emit({ type: "closed", reason: "closed" }) };
  }

  const update = (run: ReturnType<typeof setup>, id: string, status: Thread["status"]) =>
    run.update(id, { status, updatedAt: new Date(run.clock.now()).toISOString() });

  test("the next call tells the news again, in one sentence", async () => {
    const { engine, drop, connect } = await hearFailures(1);
    drop();
    await connect();
    assert.deepEqual(engine.last.spoken, ["Salut ! Bon, «Page 1» a échoué."]);
  });

  test("with more news, it tells how many and the last one", async () => {
    const { engine, drop, connect } = await hearFailures(3);
    drop();
    await connect();
    assert.deepEqual(engine.last.spoken, [
      "Salut ! Bon, 3 nouvelles. La dernière : «Page 3» a échoué.",
    ]);
  });

  test("a call that drops during its first words does not use up their news", async () => {
    const { engine, drop, connect, wait } = await hearFailures(1);
    drop();
    await connect();
    engine.last.emit({ type: "closed", reason: "closed" });
    await wait(1_000);
    await connect();
    assert.deepEqual(engine.last.spoken, ["Salut ! Bon, «Page 1» a échoué."]);
  });

  test("news is not told again once the user spoke, or went on with the thread", async () => {
    for (const goOn of [
      ({ session }: Awaited<ReturnType<typeof hearFailures>>) =>
        session.emit({ type: "speech", speaker: "user", text: "D'accord" }),
      (run: Awaited<ReturnType<typeof hearFailures>>) =>
        run.update("t1", { status: "running", latestRunId: "run-2" }),
    ]) {
      const run = await hearFailures(1);
      goOn(run);
      run.drop();
      await run.wait(6 * 60_000);
      assert.deepEqual(run.push.sent, []);
      await run.connect();
      assert.doesNotMatch(run.engine.last.spoken.join(), /Page 1/);
    }
  });

  test("without another call, what failed or waits leaves as an alert, once", async () => {
    const { drop, push, open, wait, engine } = await hearFailures(2);
    drop();
    await wait(6 * 60_000 - 1);
    assert.deepEqual(push.sent, []);
    await wait(1);
    assert.deepEqual(
      push.sent.map(({ threadId }) => threadId),
      ["t1", "t2"],
    );

    // A call that never connects.
    await open();
    engine.last.emit({ type: "closed", reason: "failed" });
    await wait(10 * 60_000);
    assert.equal(push.sent.length, 2);
  });

  test("the alert does not leave when the call is back", async () => {
    const { drop, push, connect, wait } = await hearFailures(1);
    drop();
    await wait(5 * 60_000);
    await connect();
    await wait(10 * 60_000);
    assert.deepEqual(push.sent, []);
  });

  test("a call that never connects does not use up what came since the last one", async () => {
    const run = setup([RUNNING]);
    await run.sessions.close("d1", await run.connect());
    await run.wait(60_000);
    update(run, "t1", "failed");
    await run.wait(60_000);

    const { sessionId } = (await run.open()) as { sessionId: string };
    await run.sessions.close("d1", sessionId);
    await run.wait(1_000);
    await run.connect();

    assert.deepEqual(run.engine.last.spoken, [
      "Salut ! Bon, depuis ton dernier appel, «Checkout» a échoué.",
    ]);
  });

  test("what completes just before the user ends the call is told in the next one", async () => {
    const run = setup([RUNNING]);
    const id = await run.connect();
    run.engine.last.emit({ type: "speech", speaker: "user", text: "Bon, à plus" });
    update(run, "t1", "completed");
    await run.wait(1_000);
    await run.sessions.close("d1", id);
    await run.wait(60_000);
    await run.connect();

    assert.deepEqual(run.engine.last.spoken, [
      "Salut ! Bon, «Checkout» a fini, mais je n'ai pas pu lire sa réponse.",
    ]);
  });
});

describe("the agent's question changes while the user answers", () => {
  const asks = (text: string): AgentRequest => ({
    type: "questions",
    questions: [
      {
        id: "q",
        text,
        options: [
          { label: "Oui", value: "yes" },
          { label: "Non", value: "no" },
        ],
        multiSelect: false,
        allowsFreeAnswer: false,
      },
    ],
  });
  const waitsFor = (id: string) => ({
    pendingRequest: { id, kind: "user_input" as const, userOnly: false },
  });

  async function firstQuestion() {
    const run = setup([{ ...RUNNING, ...waitsFor("r1") }]);
    run.backend.requests.set("r1", asks("Je lance les tests ?"));
    run.backend.requests.set("r2", asks("Je supprime la base de production ?"));
    await run.connect();
    return {
      ...run,
      say: (text: string) => run.engine.last.emit({ type: "speech", speaker: "user", text }),
      yes: () => run.call("answer_request", { task: "Checkout", answers: [["Oui"]] }),
      answered: () =>
        run.backend.commands.flatMap((each) => (each.type === "respond" ? [each.requestId] : [])),
    };
  }

  test("the answer goes to no other question, and the new one is read", async () => {
    const { update, say, call, yes, answered } = await firstQuestion();

    // Answered in T3 meanwhile, and the agent asks the next thing.
    update("t1", waitsFor("r2"));
    say("oui");
    // The model may look at the options before it answers: the user heard nothing of them.
    await call("read_request", { task: "Checkout" });
    const refused = (await yes()) as { error: string; questions: Array<{ question: string }> };

    assert.equal(refused.error, "question_changed");
    assert.equal(refused.questions[0]?.question, "Je supprime la base de production ?");
    assert.deepEqual(answered(), []);

    say("oui");
    await yes();
    assert.deepEqual(answered(), ["r2"]);
  });

  test("an answer to the new question is sent once it was announced", async () => {
    const { update, say, yes, wait, engine, answered } = await firstQuestion();
    say("oui");
    await yes();

    update("t1", waitsFor("r2"));
    await wait(5_000);
    assert.match(engine.last.spoken.at(-1) ?? "", /base de production/);
    say("oui");
    await yes();

    assert.deepEqual(answered(), ["r1", "r2"]);
  });

  test("in a new call, what waits now can be answered at once", async () => {
    const { update, say, yes, connect, answered } = await firstQuestion();
    update("t1", waitsFor("r2"));

    await connect();
    say("oui");
    await yes();

    assert.deepEqual(answered(), ["r2"]);
  });
});

describe("the call stops and the user did not end it", () => {
  const problem = (reason: CallProblem["reason"]) => ({ reason, backAt: null });

  test("a companion that stops says so before it closes the call", async () => {
    const { engine, sessions, connect, wait } = setup();
    const id = await connect();

    const stopping = sessions.closeAll();
    await settle();
    await wait(4_999);
    assert.equal(engine.last.spoken.at(-1), "T3 Voice s'arrête. Rappelle dans une minute.");
    assert.equal(engine.last.closed, false);
    await wait(1);
    await stopping;

    assert.equal(engine.last.closed, true);
    assert.deepEqual(sessions.problemOf("d1", id), problem("stopping"));
  });

  test("the phone can ask why the voice engine ended it, also before the companion knows", async () => {
    const { engine, sessions, connect } = setup();
    const id = await connect();
    assert.deepEqual(sessions.problemOf("d1", id), problem("engine_closed"));

    engine.last.emit({ type: "closed", reason: "closed" });

    assert.deepEqual(sessions.problemOf("d1", id), problem("engine_closed"));
  });

  test("there is no problem to tell when the user ended it", async () => {
    const { engine, sessions, connect, call, wait } = setup();
    const id = await connect();
    await call("end_session", {});
    assert.equal(sessions.problemOf("d1", id), null);
    await wait(5_000);
    assert.equal(sessions.problemOf("d1", id), null);

    const next = await connect();
    await call("end_session", {});
    // Before the companion does.
    engine.last.emit({ type: "closed", reason: "closed" });
    assert.equal(sessions.problemOf("d1", next), null);
  });

  test("a quota that is gone stays the reason when the engine closes first", async () => {
    const { engine, sessions, connect } = setup();
    const id = await connect();
    engine.last.emit({ type: "request_failed", cause: "quota" });

    engine.last.emit({ type: "closed", reason: "failed" });

    assert.deepEqual(sessions.problemOf("d1", id), problem("quota"));
  });
});

test("the first call of each day says that the access to T3 ends, from 7 days before", async () => {
  // The fake clock starts on 26 October.
  const { clock, engine, sessions, connect } = setup([], "2026-11-03T08:00:00Z");
  const heard: string[] = [];
  for (let day = 0; day < 9; day++) {
    await connect();
    heard.push(engine.last.spoken[0] ?? "");
    const again = await connect();
    assert.equal(engine.last.spoken[0], "Salut ! Calme plat : rien ne tourne.");
    await sessions.close("d1", again);
    clock.advance(24 * 3_600_000);
  }

  const warning = (when: string) =>
    `Salut ! Je perds l'accès à T3 ${when}. D'ici là, relance t3-voice setup sur ton Mac. Calme plat : rien ne tourne.`;
  assert.deepEqual(heard, [
    "Salut ! Calme plat : rien ne tourne.",
    ...[7, 6, 5, 4, 3].map((days) => warning(`dans ${days} jours`)),
    warning("après-demain"),
    warning("demain"),
    warning("aujourd’hui"),
  ]);
});
