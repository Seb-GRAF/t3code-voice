import assert from "node:assert/strict";
import { describe, test } from "node:test";
import {
  type CodexVoiceSettings,
  runServe,
  type SummarizerSettings,
  type VoiceEngineSettings,
} from "../../../../src/adapters/cli/serve.ts";
import type {
  ActivityItem,
  ApiServerOptions,
  ThreadListEvent,
} from "../../../../src/ports/apiServer.ts";
import { T3IncompatibleError } from "../../../../src/ports/t3Backend.ts";
import {
  followedTask,
  pairedDevice,
  project,
  provider,
  providerModel,
  thread,
} from "../../builders.ts";
import {
  FakeAccountVoices,
  FakeClock,
  FakePlanQuota,
  FakePushSender,
  FakeSummarizer,
  FakeT3Connector,
  FakeVoiceEngine,
  InMemoryConfigStore,
  InMemoryTaskRegistry,
  settle,
} from "../../fakePorts.ts";

const NOW = new Date("2026-10-26T12:00:00.000Z");

function setUpStore(): InMemoryConfigStore {
  const store = new InMemoryConfigStore();
  store.config = { t3: { baseUrl: "http://127.0.0.1:3773" } };
  store.pairing = {
    baseUrl: "http://127.0.0.1:3773",
    token: "secret-pairing-token",
    scopes: ["orchestration:read", "orchestration:operate"],
    expiresAt: "2026-11-25T14:00:00.000Z",
  };
  store.openAiKey = "sk-test-key-123456";
  return store;
}

class ClosableTaskRegistry extends InMemoryTaskRegistry {
  closed = false;
  override close() {
    this.closed = true;
  }
}

function serve(store: InMemoryConfigStore, t3 = new FakeT3Connector()) {
  const lines: string[] = [];
  const engines: VoiceEngineSettings[] = [];
  const engine = new FakeVoiceEngine();
  const codexSettings: CodexVoiceSettings[] = [];
  const codexEngine = new FakeVoiceEngine({
    model: "gpt-live-1-codex",
    billing: "plan_quota",
    usdPerMinute: 0,
  });
  // Codex is not installed, unless a test says otherwise.
  const planQuota = new FakePlanQuota();
  planQuota.reading = "unreadable";
  const summarizers: SummarizerSettings[] = [];
  const push = new FakePushSender();
  const clock = new FakeClock(NOW.getTime());
  const started: ApiServerOptions[] = [];
  const registry = new ClosableTaskRegistry();
  let closed = false;
  let stop = () => {};
  const done = runServe({
    store,
    t3,
    startServer: async (options) => {
      started.push(options);
      return {
        url: `http://${options.host}:${options.port}`,
        close: async () => {
          closed = true;
        },
      };
    },
    waitForStop: () => new Promise<void>((resolve) => (stop = resolve)),
    voiceEngine: (settings) => {
      engines.push(settings);
      return engine;
    },
    codexVoice: (settings) => {
      codexSettings.push(settings);
      return {
        engine: codexEngine,
        quota: planQuota,
        voices: new FakeAccountVoices(),
        summarizer: new FakeSummarizer(),
      };
    },
    summarizer: (settings) => {
      summarizers.push(settings);
      return new FakeSummarizer();
    },
    pushSender: () => push,
    openTaskRegistry: () => registry,
    imageFiles: { read: async () => null },
    out: (line) => lines.push(line),
    clock,
  });
  const listenOptions = () =>
    started.map(
      ({
        activity: _activity,
        voiceSessions: _voiceSessions,
        threads: _threads,
        planQuota: _planQuota,
        accountVoices: _accountVoices,
        isRevoked: _isRevoked,
        savePushAddress: _save,
        pauseAlerts: _pause,
        ...rest
      }) => rest,
    );
  const activity = () => started[0]?.activity();
  return {
    lines,
    engines,
    codexSettings,
    codexEngine,
    planQuota,
    summarizers,
    push,
    clock,
    engine,
    registry,
    started,
    listenOptions,
    activity,
    done,
    stop: () => stop(),
    isClosed: () => closed,
  };
}

describe("runServe", () => {
  test("connects to T3, then listens on loopback port 8787 by default, until asked to stop", async () => {
    const t3 = new FakeT3Connector();
    const run = serve(setUpStore(), t3);
    await settle();

    assert.deepEqual(run.listenOptions(), [{ host: "127.0.0.1", port: 8787 }]);
    assert.deepEqual(t3.calls, [
      "connect http://127.0.0.1:3773 with token",
      "checkServer http://127.0.0.1:3773",
    ]);
    assert.deepEqual(run.lines, [
      "Connected to T3 0.1.0 at http://127.0.0.1:3773.",
      "Listening on http://127.0.0.1:8787 (0 paired devices).",
    ]);
    assert.equal(run.isClosed(), false);
    run.stop();
    await run.done;
    assert.equal(run.isClosed(), true);
    assert.equal(t3.backend.closed, true);
  });

  test("uses the address and the client IP header from the config", async () => {
    const store = setUpStore();
    store.config = {
      t3: { baseUrl: "http://127.0.0.1:3773" },
      server: { host: "127.0.0.1", port: 9000, clientIpHeader: "cf-connecting-ip" },
    };

    const run = serve(store);
    await settle();
    run.stop();
    await run.done;

    assert.deepEqual(run.listenOptions(), [
      { host: "127.0.0.1", port: 9000, clientIpHeader: "cf-connecting-ip" },
    ]);
  });

  test("refuses to start before setup", async () => {
    const run = serve(new InMemoryConfigStore());

    await assert.rejects(run.done, /t3-voice setup/);
    assert.deepEqual(run.started, []);
  });

  test("refuses to start when T3 is not a tested version (fail closed)", async () => {
    const t3 = new FakeT3Connector();
    t3.serverVersion = "9.9.9";
    const run = serve(setUpStore(), t3);

    await assert.rejects(run.done, T3IncompatibleError);
    assert.deepEqual(run.started, []);
    assert.equal(run.registry.closed, true);
  });

  test("stops when T3 fails for good, for example after an upgrade to an untested version", async () => {
    const t3 = new FakeT3Connector();
    const run = serve(setUpStore(), t3);
    await settle();

    t3.backend.subscriber?.onFatalError?.(new T3IncompatibleError(["server version is 9.9.9"]));

    await assert.rejects(run.done, T3IncompatibleError);
    assert.equal(run.isClosed(), true);
    assert.equal(t3.backend.closed, true);
  });

  describe("activity", () => {
    test("lists running threads, and threads that finished in the last 24 hours", async () => {
      const t3 = new FakeT3Connector();
      t3.backend.projects = [project("p1", "Joombo")];
      t3.backend.threads = [
        thread("t1", {
          title: "Fix the Reviews tests",
          status: "running",
          activeRunStatus: "running",
          updatedAt: "2026-10-26T11:58:00.000Z",
        }),
        thread("t2", {
          title: "Bump Rails",
          pendingRequest: { id: "r1", kind: "command", userOnly: false },
          activeRunStatus: "running",
          updatedAt: "2026-10-26T11:50:00.000Z",
        }),
        thread("t3", {
          title: "Which database?",
          pendingRequest: { id: "r2", kind: "user_input", userOnly: false },
          updatedAt: "2026-10-26T11:40:00.000Z",
        }),
        thread("t4", {
          title: "Add a README",
          status: "completed",
          updatedAt: "2026-10-26T09:00:00.000Z",
        }),
        thread("t5", {
          title: "Deploy",
          status: "failed",
          lastError: {
            message: "usage limit",
            failureClass: "usage_limit",
            resumesAt: null,
            autoResume: false,
          },
          updatedAt: "2026-10-26T10:00:00.000Z",
        }),
        thread("old", {
          title: "Yesterday's work",
          status: "completed",
          updatedAt: "2026-10-25T11:59:59.000Z",
        }),
        thread("archived", {
          status: "completed",
          archived: true,
          updatedAt: "2026-10-26T11:00:00.000Z",
        }),
        thread("sub", {
          status: "completed",
          parentThreadId: "t1",
          updatedAt: "2026-10-26T11:00:00.000Z",
        }),
      ];
      const run = serve(setUpStore(), t3);
      await settle();

      assert.deepEqual(run.activity(), {
        running: [
          {
            threadId: "t1",
            title: "Fix the Reviews tests",
            project: "Joombo",
            state: "running",
            updatedAt: "2026-10-26T11:58:00.000Z",
          },
          {
            threadId: "t2",
            title: "Bump Rails",
            project: "Joombo",
            state: "waiting_for_approval",
            updatedAt: "2026-10-26T11:50:00.000Z",
          },
          {
            threadId: "t3",
            title: "Which database?",
            project: "Joombo",
            state: "waiting_for_input",
            updatedAt: "2026-10-26T11:40:00.000Z",
          },
        ],
        finished: [
          {
            threadId: "t5",
            title: "Deploy",
            project: "Joombo",
            state: "failed",
            updatedAt: "2026-10-26T10:00:00.000Z",
          },
          {
            threadId: "t4",
            title: "Add a README",
            project: "Joombo",
            state: "completed",
            updatedAt: "2026-10-26T09:00:00.000Z",
          },
        ],
      });
      run.stop();
      await run.done;
    });

    test("follows T3's awareness rule: interrupted, cancelled, queued and never-run threads are left out", async () => {
      const t3 = new FakeT3Connector();
      const recent = "2026-10-26T11:00:00.000Z";
      t3.backend.threads = [
        thread("done", { status: "completed", updatedAt: recent }),
        thread("never-run", { status: "idle", updatedAt: recent }),
        thread("interrupted", { status: "interrupted", updatedAt: recent }),
        thread("cancelled", { status: "cancelled", updatedAt: recent }),
        thread("rolled-back", { status: "rolled_back", updatedAt: recent }),
        thread("queued", { status: "queued", updatedAt: recent }),
        thread("starting", { status: "starting", updatedAt: recent }),
        thread("checkpoint", { status: "waiting", updatedAt: recent }),
        thread("auth", {
          status: "running",
          pendingRequest: { id: "r1", kind: "auth_refresh", userOnly: false },
          updatedAt: recent,
        }),
        thread("async-question", {
          status: "running",
          pendingRequest: { id: "r2", kind: "user_input", userOnly: false },
          updatedAt: recent,
        }),
        thread("question-after-run", {
          status: "completed",
          pendingRequest: { id: "r3", kind: "user_input", userOnly: false },
          updatedAt: recent,
        }),
      ];
      const run = serve(setUpStore(), t3);
      await settle();

      const states = (items: ActivityItem[] = []) =>
        Object.fromEntries(items.map((item) => [item.threadId, item.state]));
      assert.deepEqual(states(run.activity()?.running), {
        starting: "running",
        checkpoint: "running",
        auth: "running",
        "async-question": "waiting_for_input",
        "question-after-run": "waiting_for_input",
      });
      assert.deepEqual(states(run.activity()?.finished), { done: "completed" });
      run.stop();
      await run.done;
    });

    test("keeps the list small: 10 running and 10 finished threads at most, the latest first", async () => {
      const t3 = new FakeT3Connector();
      const minutesAgo = (minutes: number) =>
        new Date(NOW.getTime() - minutes * 60_000).toISOString();
      for (let index = 0; index < 12; index++) {
        t3.backend.threads.push(
          thread(`running-${index}`, { status: "running", updatedAt: minutesAgo(index) }),
          thread(`done-${index}`, { status: "completed", updatedAt: minutesAgo(index) }),
        );
      }
      const run = serve(setUpStore(), t3);
      await settle();

      const activity = run.activity();
      assert.equal(activity?.running.length, 10);
      assert.equal(activity?.finished.length, 10);
      assert.equal(activity?.running[0]?.threadId, "running-0");
      assert.equal(activity?.finished[9]?.threadId, "done-9");
      assert.equal(activity?.running[0]?.project, null, "T3 sent no project p1");
      run.stop();
      await run.done;
    });

    test("is unavailable while T3 reconnects", async () => {
      const t3 = new FakeT3Connector();
      const run = serve(setUpStore(), t3);
      await settle();
      assert.notEqual(run.activity(), null);

      t3.backend.subscriber?.onConnectionChange?.("reconnecting");
      assert.equal(run.activity(), null);
      t3.backend.subscriber?.onConnectionChange?.("connected");
      assert.notEqual(run.activity(), null);
      run.stop();
      await run.done;
    });
  });
});

describe("the app's list of threads", () => {
  test("shows what a thread asks once T3 gave it, and only a question", async () => {
    const t3 = new FakeT3Connector();
    const run = serve(setUpStore(), t3);
    await settle();
    const events: ThreadListEvent[] = [];
    run.started[0]?.threads.watch({ send: (event) => events.push(event), end: () => {} });
    const question = {
      id: "q1",
      text: "Quelle base ?",
      options: [],
      multiSelect: false,
      allowsFreeAnswer: true,
    };
    t3.backend.requests.set("r1", { type: "questions", questions: [question] });
    t3.backend.requests.set("r2", {
      type: "permission",
      permission: "command",
      prompt: "git push",
      reason: null,
    });

    for (const [threadId, id, kind] of [
      ["t1", "r1", "user_input"],
      ["t2", "r2", "command"],
    ] as const) {
      t3.backend.subscriber?.onEvent({
        type: "thread.updated",
        sequence: 2,
        thread: thread(threadId, { pendingRequest: { id, kind, userOnly: false } }),
      });
    }
    await settle();

    const asked = events.map(({ data }) => "asks" in data && [data.id, data.asks]);
    assert.deepEqual(asked, [
      ["t1", null],
      ["t2", null],
      ["t1", "Quelle base ?"],
    ]);
    run.stop();
    await run.done;
  });
});

describe("push addresses", () => {
  test("an iPhone paired again takes its address back from its old device", async () => {
    const store = setUpStore();
    store.devices = [pairedDevice({ id: "old" }), pairedDevice({ id: "new" })];
    const run = serve(store);
    await settle();
    const address = { token: "ab".repeat(32), topic: "com.example.t3voice" };

    await run.started[0]?.savePushAddress("old", address);
    await run.started[0]?.savePushAddress("new", address);

    assert.deepEqual(
      store.devices.map((device) => device.push),
      [undefined, address],
    );
    run.stop();
    await run.done;
  });

  test("a pause of the alerts goes on after a restart", async () => {
    const store = setUpStore();
    store.devices = [pairedDevice({ id: "phone" })];
    const first = serve(store);
    await settle();
    const until = new Date(first.clock.now() + 60 * 60_000);
    await first.started[0]?.pauseAlerts("phone", until);
    first.stop();
    await first.done;

    const second = serve(store);
    await settle();

    assert.equal(store.devices[0]?.alertsPausedUntil, until.toISOString());
    assert.equal(first.clock.pendingTimers(), 0);
    assert.notEqual(second.clock.pendingTimers(), 0);
    second.stop();
    await second.done;
  });
});

describe("voice sessions", () => {
  test("with an OpenAI key, sessions open with GPT-Live and the configured settings", async () => {
    const store = setUpStore();
    store.config = { t3: { baseUrl: "http://127.0.0.1:3773" }, voice: { voice: "cedar" } };
    const run = serve(store);
    await settle();

    const result = await run.started[0]?.voiceSessions.open("d1", {
      sdpOffer: "v=0",
      timeZone: null,
    });

    assert.equal(result?.status, "opened");
    assert.deepEqual(run.engines, [
      {
        apiKey: "sk-test-key-123456",
        model: "gpt-live-1",
        voice: "cedar",
        delegationModel: "gpt-5.6-terra",
      },
    ]);
    assert.deepEqual(run.summarizers, [{ apiKey: "sk-test-key-123456", model: "gpt-5.4-mini" }]);
    assert.ok(run.lines.every((line) => !line.includes("sk-test")));
    run.stop();
    await run.done;
  });

  test("with enough of the plan's quota left, sessions open on Codex with the configured settings", async () => {
    const store = setUpStore();
    store.config = {
      t3: { baseUrl: "http://127.0.0.1:3773" },
      voice: { codexModel: "gpt-5.6-sol", acceptedCodexVersions: ["0.164.0"] },
    };
    const run = serve(store);
    run.planQuota.reading = { fiveHourPercentLeft: 50, weekPercentLeft: 50, limitReached: false };
    await settle();

    const result = await run.started[0]?.voiceSessions.open("d1", {
      sdpOffer: "v=0",
      timeZone: null,
    });

    assert.equal(result?.status, "opened");
    assert.equal(run.codexEngine.sessions.length, 1);
    assert.deepEqual(run.codexSettings, [
      { model: "gpt-5.6-sol", reasoningEffort: "low", acceptedVersions: ["0.164.0"] },
    ]);
    run.stop();
    await run.done;
  });

  test("the share of the plan's quota sessions leave to the agents comes from the config", async () => {
    const store = setUpStore();
    store.config = { t3: { baseUrl: "http://127.0.0.1:3773" }, voice: { minPlanQuotaPercent: 60 } };
    const run = serve(store);
    run.planQuota.reading = { fiveHourPercentLeft: 50, weekPercentLeft: 90, limitReached: false };
    await settle();

    await run.started[0]?.voiceSessions.open("d1", { sdpOffer: "v=0", timeZone: null });

    assert.equal(run.codexEngine.sessions.length, 0);
    assert.equal(run.engine.sessions.length, 1);
    run.stop();
    await run.done;
  });

  test("without an OpenAI key, sessions open on Codex while the plan's quota allows", async () => {
    const store = setUpStore();
    store.openAiKey = null;
    const run = serve(store);
    run.planQuota.reading = { fiveHourPercentLeft: 50, weekPercentLeft: 50, limitReached: false };
    await settle();

    const result = await run.started[0]?.voiceSessions.open("d1", {
      sdpOffer: "v=0",
      timeZone: null,
    });

    assert.equal(result?.status, "opened");
    assert.equal(run.codexEngine.sessions.length, 1);
    run.stop();
    await run.done;
  });

  test("the app gets the plan's quota, and the share under which no call opens", async () => {
    const quota = async (openAiKey: string | null) => {
      const store = setUpStore();
      store.openAiKey = openAiKey;
      const run = serve(store);
      run.planQuota.reading = {
        fiveHourPercentLeft: null,
        weekPercentLeft: 63,
        limitReached: false,
      };
      await settle();
      const left = await run.started[0]?.planQuota();
      run.stop();
      await run.done;
      return left;
    };
    const left = { fiveHourPercentLeft: null, weekPercentLeft: 63 };

    assert.deepEqual(await quota(null), { ...left, callsStopUnder: 20 });
    // Calls go on with the key.
    assert.deepEqual(await quota("sk-test"), { ...left, callsStopUnder: null });
  });

  test("without an OpenAI key or Codex, serve still starts, says so, and sessions are unavailable", async () => {
    const store = setUpStore();
    store.openAiKey = null;
    const run = serve(store);
    await settle();

    const result = await run.started[0]?.voiceSessions.open("d1", {
      sdpOffer: "v=0",
      timeZone: null,
    });

    assert.deepEqual(result, { status: "unavailable" });
    assert.deepEqual(run.summarizers, []);
    assert.ok(
      run.lines.includes(
        "No OpenAI key in /home/me/.config/t3voice/openai.env: voice sessions open on Codex only, while 20 % of the plan's quota is left.",
      ),
    );
    run.stop();
    await run.done;
  });

  test("stopping serve ends the open sessions, so none keeps costing", async () => {
    const run = serve(setUpStore());
    await settle();
    await run.started[0]?.voiceSessions.open("d1", { sdpOffer: "v=0", timeZone: null });

    run.stop();
    await run.done;

    assert.equal(run.engine.last.closed, true);
  });

  test("a task started by voice goes to T3 and into the task registry", async () => {
    const store = setUpStore();
    store.devices = [pairedDevice({ id: "d1" })];
    const t3 = new FakeT3Connector();
    t3.backend.projects = [project("p1", "Joombo")];
    t3.backend.config = {
      providers: [provider("codex", { displayName: "Codex", models: [providerModel("m", "M")] })],
      defaultRuntimeMode: "full-access",
      defaultModel: null,
    };
    const run = serve(store, t3);
    await settle();
    await run.started[0]?.voiceSessions.open("d1", { sdpOffer: "v=0", timeZone: null });

    run.engine.last.emit({
      type: "tool_call",
      callId: "c1",
      name: "start_task",
      arguments: { agent: "codex", project: "joombo", prompt: "Corriger les tests" },
    });
    await settle();

    assert.equal(t3.backend.commands[0]?.type, "launch");
    assert.deepEqual(
      run.registry.followedTasks().map((task) => task.threadId),
      ["launched-1"],
    );
    run.stop();
    await run.done;
  });

  test("while T3 reconnects, the voice tools say T3 is unavailable", async () => {
    const store = setUpStore();
    store.devices = [pairedDevice({ id: "d1" })];
    const t3 = new FakeT3Connector();
    t3.backend.projects = [project("p1", "Joombo")];
    const run = serve(store, t3);
    await settle();
    await run.started[0]?.voiceSessions.open("d1", { sdpOffer: "v=0", timeZone: null });

    t3.backend.subscriber?.onConnectionChange?.("reconnecting");
    run.engine.last.emit({ type: "tool_call", callId: "c1", name: "list_projects", arguments: {} });
    await settle();

    assert.deepEqual(run.engine.last.toolResults, [
      { callId: "c1", result: { error: "t3_unavailable" } },
    ]);
    run.stop();
    await run.done;
  });

  test("a device revoked by the CLI gets no T3 data from its open session", async () => {
    const store = setUpStore();
    store.devices = [pairedDevice({ id: "d1" })];
    const run = serve(store);
    await settle();
    await run.started[0]?.voiceSessions.open("d1", { sdpOffer: "v=0", timeZone: null });

    await store.revokeDevice("d1", "2026-10-26T12:00:00.000Z");
    run.engine.last.emit({ type: "tool_call", callId: "c1", name: "list_projects", arguments: {} });
    await settle();

    assert.deepEqual(run.engine.last.toolResults, [
      { callId: "c1", result: { error: "device_revoked" } },
    ]);
    assert.equal(run.engine.last.closed, true);
    run.stop();
    await run.done;
  });

  test("summaries use the summary model of the config", async () => {
    const store = setUpStore();
    store.config = {
      t3: { baseUrl: "http://127.0.0.1:3773" },
      voice: { summaryModel: "gpt-5.4-nano" },
    };
    const run = serve(store);
    await settle();

    assert.deepEqual(run.summarizers, [{ apiKey: "sk-test-key-123456", model: "gpt-5.4-nano" }]);
    assert.equal(run.engines[0]?.model, "gpt-live-1");
    run.stop();
    await run.done;
  });
});

describe("announcements", () => {
  function followedRun(store = setUpStore()) {
    store.devices = [pairedDevice({ id: "d1" })];
    const t3 = new FakeT3Connector();
    t3.backend.projects = [project("p1", "Joombo")];
    t3.backend.threads = [thread("t1", { status: "running", latestRunId: "run-1" })];
    const run = serve(store, t3);
    run.registry.tasks = [followedTask("t1", { spokenName: "tests Reviews" })];
    const finish = (status: "failed" | "completed") =>
      t3.backend.subscriber?.onEvent({
        type: "thread.updated",
        sequence: 2,
        thread: thread("t1", { status, latestRunId: "run-1" }),
      });
    return { run, fail: () => finish("failed"), complete: () => finish("completed") };
  }

  test("a followed task that fails is announced in the open session", async () => {
    const { run, fail } = followedRun();
    await settle();
    await run.started[0]?.voiceSessions.open("d1", { sdpOffer: "v=0", timeZone: null });

    fail();
    await settle();

    assert.deepEqual(run.engine.last.spoken, ["«tests Reviews» a échoué : erreur inconnue."]);
    run.stop();
    await run.done;
  });

  test("with no session open, the news goes to the push sender", async () => {
    const { run, fail } = followedRun();
    await settle();

    fail();
    await settle();

    assert.deepEqual(run.push.sent, [
      { threadId: "t1", spokenName: "tests Reviews", project: "Joombo", state: "failed" },
    ]);
    run.stop();
    await run.done;
  });

  test("a completion still settling when serve stops is never announced", async () => {
    const { run, complete } = followedRun();
    await settle();
    complete();

    run.stop();
    await run.done;
    run.clock.advance(10_000);
    await settle();

    assert.deepEqual(run.push.sent, []);
  });
});
