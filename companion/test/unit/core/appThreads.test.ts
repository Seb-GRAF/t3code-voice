// Seam 1: the app's thread screens through the core, on a fake T3.

import assert from "node:assert/strict";
import { describe, test } from "node:test";
import { AppThreads } from "../../../src/core/appThreads.ts";
import { DecisionAnswers } from "../../../src/core/decisionAnswers.ts";
import { ShellState } from "../../../src/core/shellState.ts";
import { ThreadLauncher } from "../../../src/core/threadLauncher.ts";
import type { NewMessage, OpenThreadEvent, ThreadListEvent } from "../../../src/ports/apiServer.ts";
import type { Project, Thread, ThreadMessage } from "../../../src/ports/t3Backend.ts";
import { followedTask, project, provider, providerModel, thread } from "../builders.ts";
import { FakeClock, FakeT3Backend, InMemoryTaskRegistry, settle } from "../fakePorts.ts";

const EFFORT = {
  id: "effort",
  levels: [
    { value: "low", label: "Low" },
    { value: "xhigh", label: "Extra High" },
  ],
  defaultLevel: "low",
};

function setup(threads: Thread[], projects: Project[] = [project("p1", "Joombo")]) {
  const shell = new ShellState();
  shell.apply({ type: "snapshot", sequence: 1, projects, threads });
  const backend = new FakeT3Backend();
  backend.config = {
    providers: [
      provider("claudeAgent", {
        displayName: "Claude",
        models: [
          providerModel("claude-opus-5-6", "Claude Opus 5.6", EFFORT),
          providerModel("claude-haiku-5-5", "Claude Haiku 5.5"),
        ],
      }),
      provider("codex", { enabled: false, models: [providerModel("gpt-6", "GPT-6")] }),
    ],
    defaultRuntimeMode: "full-access",
    defaultModel: null,
  };
  const registry = new InMemoryTaskRegistry();
  const read: Array<[path: string, folder: string]> = [];
  let ids = 0;
  const newId = () => `id-${++ids}`;
  const decisionAnswers = new DecisionAnswers(registry);
  const app = new AppThreads({
    backend,
    registry,
    shell: () => shell,
    launcher: new ThreadLauncher({ backend, clock: new FakeClock(), newId }),
    decisionAnswers,
    imageFiles: {
      read: async (path, folder) => {
        read.push([path, folder]);
        return { contentType: "image/png", bytes: new Uint8Array([1]) };
      },
    },
    requests: () => new Map(),
    newId,
  });
  const update = (id: string, fields: Partial<Thread>) => {
    shell.apply({
      type: "thread.updated",
      sequence: 2,
      thread: { ...(shell.threads.get(id) as Thread), ...fields },
    });
    app.threadChanged(id);
  };
  return { app, shell, backend, registry, decisionAnswers, read, update };
}

function watchList(app: AppThreads) {
  const events: ThreadListEvent[] = [];
  app.watch({ send: (event) => events.push(event), end: () => {} });
  return events;
}

async function openThread(app: AppThreads, id: string) {
  const events: OpenThreadEvent[] = [];
  const state = { ended: false };
  const close = await app.open(id, {
    send: (event) => events.push(event),
    end: () => {
      state.ended = true;
    },
  });
  return { events, state, close };
}

function message(id: string, fields: Partial<ThreadMessage> = {}): ThreadMessage {
  return {
    id,
    role: "assistant",
    text: `Message ${id}`,
    runId: null,
    createdAt: "2026-10-26T10:00:00.000Z",
    streaming: false,
    images: [],
    ...fields,
  };
}

describe("the list of threads", () => {
  test("pages through the threads, also when several have the same date", () => {
    const threads = Array.from({ length: 130 }, (_, index) => thread(`t${index}`));
    const { app } = setup([
      ...threads,
      thread("archived", { archived: true }),
      thread("subagent", { parentThreadId: "t1" }),
    ]);

    const first = app.list("", null);
    const second = app.list("", first.older);
    const third = app.list("", second.older);

    const ids = [first, second, third].flatMap((page) => page.threads.map(({ id }) => id));
    assert.deepEqual([...ids].sort(), threads.map(({ id }) => id).sort());
    assert.equal(third.older, null);
  });

  test("searches titles and projects, without case or accents", () => {
    const { app } = setup(
      [
        thread("t1", { title: "Réparer l'aperçu" }),
        thread("t2", { title: "Tests", projectId: "p2" }),
      ],
      [project("p1", "Joombo"), project("p2", "Aperçus")],
    );

    assert.deepEqual(
      app
        .list("apercu", null)
        .threads.map(({ id }) => id)
        .sort(),
      ["t1", "t2"],
    );
    assert.deepEqual(
      app.list("joom", null).threads.map(({ id }) => id),
      ["t1"],
    );
  });

  test("a finished thread that left decisions waits for the user", () => {
    const { app, registry } = setup([
      thread("t1", {
        status: "completed",
        latestRunId: "r1",
        modelOptions: [{ id: "effort", value: "xhigh" }],
      }),
    ]);
    registry.follow(followedTask("t1"));
    registry.saveSummary(
      "t1",
      "completed:r1",
      { short: "Fini.", result: "fini", decisions: ["On publie ?"] },
      "2026-10-26T09:00:00.000Z",
    );

    const [item] = app.list("", null).threads;

    assert.equal(item?.state, "waiting_for_input");
    assert.deepEqual(item?.decisions, ["On publie ?"]);
    assert.equal(item?.model.effort, "xhigh");
  });

  test("sends what changed of a thread, not the date a running one moves all the time", () => {
    const { app, update } = setup([thread("t1", { status: "running" })]);
    const events = watchList(app);

    update("t1", { updatedAt: "2026-10-26T10:00:01.000Z" });
    update("t1", { updatedAt: "2026-10-26T10:00:02.000Z" });
    update("t1", { status: "completed", latestRunId: "r1" });
    update("t1", { archived: true });

    assert.deepEqual(
      events.map(({ event, data }) => [event, "state" in data ? data.state : data]),
      [
        ["thread", "running"],
        ["thread", "completed"],
        ["removed", { id: "t1" }],
      ],
    );
  });
});

describe("the subagents of a thread", () => {
  const atWork = { status: "running", activeRunStatus: "running" };

  test("shows those at work, also under one that finished, until they finish", () => {
    const { app, update } = setup([
      thread("t1"),
      thread("done", { status: "completed", parentThreadId: "t1" }),
      thread("late", { ...atWork, runStartedAt: "2026-10-26T10:05:00.000Z", parentThreadId: "t1" }),
      thread("early", {
        ...atWork,
        runStartedAt: "2026-10-26T10:01:00.000Z",
        parentThreadId: "done",
      }),
      thread("asks", {
        pendingRequest: { id: "r1", kind: "user_input", userOnly: false },
        runStartedAt: "2026-10-26T10:06:00.000Z",
        parentThreadId: "late",
      }),
      thread("t2"),
      thread("other", { ...atWork, parentThreadId: "t2" }),
    ]);
    const events = watchList(app);

    update("late", { title: "Relire le code" });
    update("early", { status: "completed", activeRunStatus: null });

    const shown = events.map(({ event, data }) => {
      assert.ok(event === "thread");
      return [data.id, ...data.agents.map((each) => `${each.parentId} > ${each.id} ${each.state}`)];
    });
    assert.deepEqual(shown, [
      ["t1", "t1 > early running", "t1 > late running", "late > asks waiting_for_input"],
      ["t1", "t1 > late running", "late > asks waiting_for_input"],
    ]);
  });

  test("one opens like a thread, and says what it does", async () => {
    const { app, backend, update } = setup([
      thread("t1"),
      thread("sub", { ...atWork, parentThreadId: "t1" }),
    ]);
    const { events } = await openThread(app, "sub");

    backend.followers.get("sub")?.onEvent({
      type: "snapshot",
      messages: [message("m1")],
      steps: [{ id: "s1", kind: "command_execution", running: true }],
    });
    update("sub", { status: "completed", activeRunStatus: null });

    assert.deepEqual(
      events.map(({ event, data }) => {
        if (event === "snapshot") return [data.thread.state, data.doing];
        return event === "thread" ? data.state : event === "doing" ? data.doing : event;
      }),
      [["running", "Lance une commande"], "completed", null],
    );
  });
});

describe("an open thread", () => {
  test("starts with the latest messages, then sends what the agent writes and does", async () => {
    const { app, backend, update } = setup([thread("t1", { status: "running" })]);
    const { events } = await openThread(app, "t1");
    const t3 = backend.followers.get("t1");

    t3?.onEvent({
      type: "snapshot",
      messages: [
        ...Array.from({ length: 41 }, (_, index) => message(`m${index}`)),
        message("wake-up", { role: "system" }),
      ],
      steps: [
        { id: "s1", kind: "command_execution", running: false },
        { id: "s2", kind: "file_change", running: true },
      ],
    });
    t3?.onEvent({ type: "step", step: { id: "s3", kind: "command_execution", running: true } });
    t3?.onEvent({ type: "step", step: { id: "s3", kind: "command_execution", running: false } });
    t3?.onEvent({ type: "message", message: message("m41", { streaming: true }) });
    update("t1", { status: "completed", latestRunId: "r1" });

    const [snapshot, ...rest] = events;
    assert.ok(snapshot?.event === "snapshot");
    assert.deepEqual(
      snapshot.data.messages.map(({ id }) => id),
      Array.from({ length: 40 }, (_, index) => `m${index + 1}`),
    );
    assert.equal(snapshot.data.older, "m1");
    assert.equal(snapshot.data.doing, "Modifie un fichier");
    assert.deepEqual(
      rest.map(({ event, data }) => [
        event,
        "doing" in data ? data.doing : "state" in data ? data.state : null,
      ]),
      [
        ["doing", "Lance une commande"],
        ["doing", "Modifie un fichier"],
        ["message", null],
        ["thread", "completed"],
        ["doing", null],
      ],
    );
  });

  test("shows the question that comes, and takes it away once answered", async () => {
    const { app, backend, update } = setup([thread("t1", { status: "running" })]);
    const question = {
      id: "q1",
      text: "Quelle couleur ?",
      options: [{ label: "Bleu", value: "blue" }],
      multiSelect: false,
      allowsFreeAnswer: true,
    };
    backend.requests.set("r1", { type: "questions", questions: [question] });
    const { events } = await openThread(app, "t1");
    backend.followers.get("t1")?.onEvent({ type: "snapshot", messages: [], steps: [] });

    update("t1", { pendingRequest: { id: "r1", kind: "user_input", userOnly: false } });
    update("t1", { updatedAt: "2026-10-26T10:00:01.000Z" });
    await settle();
    await app.answer("t1", "r1", { q1: ["blue"] }, {});
    update("t1", { pendingRequest: null });
    await settle();

    assert.deepEqual(
      events.filter(({ event }) => event === "request").map(({ data }) => data),
      [{ request: { id: "r1", type: "questions", questions: [question] } }, { request: null }],
    );
    assert.deepEqual(backend.commands, [
      {
        type: "respond",
        threadId: "t1",
        requestId: "r1",
        response: { answers: { q1: "blue" }, attachments: {} },
      },
    ]);
    await assert.rejects(app.decide("t1", "r1", "accept"), { code: "no_longer_waits" });
  });

  test("a photo alone answers a question, and every question needs an answer", async () => {
    const { app, backend } = setup([
      thread("t1", { pendingRequest: { id: "r1", kind: "user_input", userOnly: false } }),
    ]);
    const question = { options: [], multiSelect: false, allowsFreeAnswer: true };
    const questions = [
      { ...question, id: "q1", text: "Quel écran ?" },
      { ...question, id: "q2", text: "Quel navigateur ?" },
    ];
    backend.requests.set("r1", { type: "questions", questions });
    const bytes = new Uint8Array([1]);
    const photo = await app.attach("a.jpg", { contentType: "image/jpeg", bytes });

    await assert.rejects(app.answer("t1", "r1", {}, { q1: [photo] }), { code: "invalid_answers" });
    await app.answer("t1", "r1", { q2: ["Safari"] }, { q1: [photo] });

    const response = { answers: { q2: "Safari" }, attachments: { q1: [photo] } };
    assert.deepEqual(backend.commands, [
      { type: "respond", threadId: "t1", requestId: "r1", response },
    ]);
  });

  test("a secret can only be answered in T3", async () => {
    const { app, backend } = setup([
      thread("t1", { pendingRequest: { id: "r1", kind: "user_input", userOnly: true } }),
    ]);
    const { events, state } = await openThread(app, "t1");
    const t3 = backend.followers.get("t1");

    t3?.onEvent({ type: "snapshot", messages: [], steps: [] });
    t3?.onEnd();

    assert.ok(events[0]?.event === "snapshot");
    assert.deepEqual(events[0].data.request, { id: "r1", type: "answer_in_t3" });
    assert.equal(state.ended, true);
  });
});

describe("the pictures of a thread", () => {
  test("only those its messages show can be loaded", async () => {
    const { app, backend, read } = setup([thread("t1", { worktreePath: "/work/tree" })]);
    await openThread(app, "t1");
    backend.followers.get("t1")?.onEvent({
      type: "snapshot",
      messages: [
        message("m1", {
          text: 'Voilà ![avant](/tmp/avant.png) et ![après](<shots/a b.png>) ![](/tmp/c d.png "Titre")',
        }),
      ],
      steps: [],
    });

    for (const source of ["/tmp/avant.png", "shots/a b.png", "/tmp/c d.png"]) {
      await app.image("t1", source);
    }

    assert.deepEqual(read, [
      ["/tmp/avant.png", "/work/tree"],
      ["shots/a b.png", "/work/tree"],
      ["/tmp/c d.png", "/work/tree"],
    ]);
    await assert.rejects(app.image("t1", "/etc/passwd.png"), { code: "not_found" });
  });
});

describe("the model the user picks", () => {
  const opus = { instanceId: "claudeAgent", model: "claude-opus-5-6" };

  test("a new effort keeps the other options of the thread's model", async () => {
    const { app, backend } = setup([
      thread("t1", {
        model: "claude-opus-5-6",
        modelOptions: [
          { id: "contextWindow", value: "1m" },
          { id: "effort", value: "low" },
        ],
      }),
    ]);
    const send = (model: Parameters<AppThreads["send"]>[1]["model"]) =>
      app.send("t1", {
        commandId: null,
        text: "Continue",
        attachments: [],
        mode: "queue",
        model,
        decisions: [],
      });

    await send({ ...opus, effort: "xhigh" });
    await send({ instanceId: "claudeAgent", model: "claude-haiku-5-5", effort: null });
    await send(null);

    assert.deepEqual(
      backend.commands.map((command) => command.type === "send" && command.model),
      [
        {
          providerInstanceId: "claudeAgent",
          model: "claude-opus-5-6",
          options: [
            { id: "contextWindow", value: "1m" },
            { id: "effort", value: "xhigh" },
          ],
        },
        { providerInstanceId: "claudeAgent", model: "claude-haiku-5-5", options: [] },
        null,
      ],
    );
  });

  test("only the newest of each family is not older, whatever T3 still lists beside it", async () => {
    const { app, backend } = setup([]);
    backend.config.providers = [
      provider("claudeAgent", {
        models: [
          providerModel("opus-5-6", "Claude Opus 5.6"),
          providerModel("sonnet-5-6", "Claude Sonnet 5.6"),
          providerModel("opus-5-5", "Claude Opus 5.5"),
          providerModel("instant-1", "Claude Instant 1", null, true),
        ],
      }),
    ];

    const [agent] = (await app.models()).agents;

    assert.deepEqual(
      agent?.models.filter(({ older }) => !older).map(({ model }) => model),
      ["opus-5-6", "sonnet-5-6"],
    );
  });

  test("one T3 does not offer sends nothing", async () => {
    const { app, backend } = setup([thread("t1")]);
    const send = (model: { instanceId: string; model: string; effort: string | null }) =>
      app.send("t1", {
        commandId: null,
        text: "Continue",
        attachments: [],
        mode: "queue",
        model,
        decisions: [],
      });

    await assert.rejects(send({ instanceId: "codex", model: "gpt-6", effort: null }), {
      code: "unknown_model",
    });
    await assert.rejects(send({ ...opus, effort: "ultra" }), { code: "unknown_effort" });
    assert.deepEqual(backend.commands, []);
  });

  test("a new thread runs on the project's model and effort when the user picks none", async () => {
    const defaultModel = {
      providerInstanceId: "claudeAgent",
      model: "claude-opus-5-6",
      options: [{ id: "effort", value: "xhigh" }],
    };
    const { app, backend } = setup([], [project("p1", "Joombo", { defaultModel })]);

    await app.start({
      commandId: null,
      projectId: "p1",
      text: "Corrige les tests",
      attachments: [],
      model: null,
    });

    const [launch] = backend.commands;
    assert.ok(launch?.type === "launch");
    assert.deepEqual(launch.model, {
      providerInstanceId: "claudeAgent",
      model: "claude-opus-5-6",
    });
    assert.deepEqual(launch.effort, { id: "effort", value: "xhigh" });
    assert.deepEqual(launch.workspace, { type: "project_folder" });
  });
});

describe("a command id chosen by the app", () => {
  test("goes to T3 as it is, and names the message: a retry gives the same answer", async () => {
    const { app, backend } = setup([thread("t1")]);
    const message: NewMessage = {
      commandId: "c1",
      text: "Continue",
      attachments: [],
      mode: "queue",
      model: null,
      decisions: [],
    };

    assert.deepEqual(await app.send("t1", message), { messageId: "c1" });
    assert.deepEqual(await app.send("t1", message), { messageId: "c1" });

    const model = { instanceId: "claudeAgent", model: "claude-opus-5-6", effort: null };
    await app.start({
      commandId: "c2",
      projectId: "p1",
      text: "Corrige les tests",
      attachments: [],
      model,
    });
    assert.deepEqual(
      backend.commands.map((command) => command.type !== "respond" && command.commandId),
      ["c1", "c1", "c2"],
    );
  });
});

describe("the answer to a thread's decisions", () => {
  const waiting = thread("t1", { status: "completed", latestRunId: "r1" });
  const answer = (commandId: string, decisions = ["On publie ?"]): NewMessage => ({
    commandId,
    text: "Oui",
    attachments: [],
    mode: "queue",
    model: null,
    decisions,
  });

  function withDecision() {
    const all = setup([waiting]);
    const summary = { short: "Fini.", result: "fini", decisions: ["On publie ?", "Quand ?"] };
    all.registry.saveSummary("t1", "completed:r1", summary, waiting.lastUserMessageAt);
    return all;
  }

  test("goes once, from the app or by voice, also before T3 shows it", async () => {
    const { app, backend, decisionAnswers, update } = withDecision();
    const late = { code: "no_longer_waits" };

    await app.send("t1", answer("c1"));

    assert.equal(decisionAnswers.take("voice", waiting), false);
    await assert.rejects(app.send("t1", answer("c2")), late);
    update("t1", { lastUserMessageAt: "2026-10-26T11:00:00.000Z" });
    await assert.rejects(app.send("t1", answer("c2")), late);
    // The app did not hear the first answer, and tries again.
    assert.deepEqual(await app.send("t1", answer("c1")), { messageId: "c1" });
    await app.send("t1", answer("c3", []));
    assert.deepEqual(
      backend.commands.map((command) => command.type === "send" && command.commandId),
      ["c1", "c1", "c3"],
    );
  });

  test("one to a decision the agent did not leave sends nothing", async () => {
    const { app, backend } = withDecision();

    await assert.rejects(app.send("t1", answer("c1", ["On publie ?", "On merge ?"])), {
      code: "no_longer_waits",
    });
    assert.deepEqual(backend.commands, []);
  });

  test("one T3 refused leaves the decisions open", async () => {
    const { app, backend, decisionAnswers } = withDecision();
    backend.failNextCommand = "send";

    await assert.rejects(app.send("t1", answer("c1")));

    assert.equal(decisionAnswers.take("voice", waiting), true);
  });
});
