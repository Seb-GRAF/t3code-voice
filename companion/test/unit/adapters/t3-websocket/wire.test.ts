import assert from "node:assert/strict";
import { describe, test } from "node:test";
import {
  toAgentRequest,
  toProject,
  toRequestResponse,
  toShellEvent,
} from "../../../../src/adapters/t3-websocket/wire.ts";
import { shellSnapshot, wireProject, wireThread } from "./fakes.ts";

describe("toShellEvent", () => {
  test("translates a snapshot, including archived threads", () => {
    const item = shellSnapshot(
      7,
      [wireProject("p1", "joombo")],
      [wireThread("t1", { status: "running" })],
    );
    item.snapshot.archivedThreads = [
      wireThread("t2", { archivedAt: "2026-10-26T09:00:00.000Z" }),
    ] as never[];

    const event = toShellEvent(item);

    assert.equal(event?.type, "snapshot");
    if (event?.type !== "snapshot") return;
    assert.equal(event.sequence, 7);
    assert.deepEqual(event.projects, [
      {
        id: "p1",
        title: "joombo",
        workspaceRoot: "/home/me/joombo",
        newThreadWorkspace: null,
        defaultModel: null,
      },
    ]);
    assert.deepEqual(
      event.threads.map((each) => [each.id, each.status, each.archived]),
      [
        ["t1", "running", false],
        ["t2", "idle", true],
      ],
    );
  });

  test("translates a thread with a pending question and an error", () => {
    const event = toShellEvent({
      kind: "thread.updated",
      sequence: 3,
      location: "active",
      thread: wireThread("t1", {
        status: "running",
        activityRunStatus: "running",
        pendingRuntimeRequest: { id: "r1", kind: "user_input", createdAt: "x", userOnly: false },
        lastError: "Provider hiccup",
        lastErrorClass: "provider_error",
        lineage: { parentThreadId: "t0", relationshipToParent: "subagent", rootThreadId: "t0" },
      }),
    });

    assert.equal(event?.type, "thread.updated");
    if (event?.type !== "thread.updated") return;
    assert.deepEqual(event.thread.pendingRequest, {
      id: "r1",
      kind: "user_input",
      userOnly: false,
    });
    assert.deepEqual(event.thread.lastError, {
      message: "Provider hiccup",
      failureClass: "provider_error",
      resumesAt: null,
      autoResume: false,
    });
    assert.equal(event.thread.activeRunStatus, "running");
    assert.equal(event.thread.parentThreadId, "t0");
    assert.equal(event.thread.model, "claude-opus-5-5");
  });

  test("takes no message for a subagent its provider runs, unlike one started through T3", () => {
    const readOnly = (creationSource: string) => {
      const event = toShellEvent({
        kind: "thread.updated",
        sequence: 4,
        location: "active",
        thread: wireThread("t1", {
          creationSource,
          lineage: { parentThreadId: "t0", relationshipToParent: "subagent", rootThreadId: "t0" },
        }),
      });
      return event?.type === "thread.updated" && event.thread.readOnly;
    };

    assert.equal(readOnly("provider"), true);
    assert.equal(readOnly("mcp"), false);
  });

  test("reads the latest run, the work it left behind, and whether the user dismissed it", () => {
    const event = toShellEvent({
      kind: "thread.updated",
      sequence: 5,
      location: "active",
      thread: wireThread("t1", {
        status: "completed",
        latestRunId: "run-2",
        pendingBackgroundTasks: [
          { taskId: "a", kind: "command", description: "npm run dev" },
          { taskId: "b", kind: "subagent" },
          { taskId: "c", kind: "monitor", awaited: true, needsUserAction: true },
        ],
        settledOverride: "settled",
      }),
    });

    assert.equal(event?.type, "thread.updated");
    if (event?.type !== "thread.updated") return;
    assert.equal(event.thread.latestRunId, "run-2");
    const silent = { description: null, awaited: false, needsUserAction: false };
    assert.deepEqual(event.thread.backgroundTasks, [
      { ...silent, kind: "command", description: "npm run dev" },
      { ...silent, kind: "subagent" },
      { ...silent, kind: "monitor", awaited: true, needsUserAction: true },
    ]);
    assert.equal(event.thread.settled, true);
  });

  test("what wakes the agent does not count as the user's last message", () => {
    const lastUserMessageAt = (fields: Record<string, unknown>) => {
      const event = toShellEvent({
        kind: "thread.updated",
        sequence: 5,
        location: "active",
        thread: wireThread("t1", fields),
      });
      return event?.type === "thread.updated" ? event.thread.lastUserMessageAt : undefined;
    };
    const latestUserMessageAt = "2026-12-29T13:26:34.000Z";
    const latestUserAuthoredMessageAt = "2026-12-29T13:04:31.000Z";

    assert.equal(
      lastUserMessageAt({ latestUserMessageAt, latestUserAuthoredMessageAt }),
      latestUserAuthoredMessageAt,
    );
    assert.equal(lastUserMessageAt({ latestUserMessageAt }), latestUserMessageAt);
  });

  test("an older server without these fields reads as no run, no work left, not dismissed", () => {
    const event = toShellEvent({
      kind: "thread.updated",
      sequence: 5,
      location: "active",
      thread: wireThread("t1", { status: "completed" }),
    });

    if (event?.type !== "thread.updated") return assert.fail("not a thread update");
    assert.equal(event.thread.latestRunId, null);
    assert.deepEqual(event.thread.backgroundTasks, []);
    assert.equal(event.thread.settled, false);
  });

  test("reads when a usage limit ends, and whether T3 resumes the run by itself", () => {
    const failed = (fields: Record<string, unknown>) => {
      const event = toShellEvent({
        kind: "thread.updated",
        sequence: 6,
        location: "active",
        thread: wireThread("t1", {
          status: "failed",
          lastError: "Usage limit reached",
          lastErrorClass: "usage_limit",
          ...fields,
        }),
      });
      if (event?.type !== "thread.updated") throw new Error("not a thread update");
      return event.thread.lastError;
    };

    assert.deepEqual(failed({ usageLimitResetAt: "2026-10-26T15:00:00.000Z" }), {
      message: "Usage limit reached",
      failureClass: "usage_limit",
      resumesAt: "2026-10-26T15:00:00.000Z",
      autoResume: false,
    });
    assert.deepEqual(
      failed({
        usageLimitResetAt: "2026-10-26T15:00:00.000Z",
        limitRecovery: { runId: "run-1", resetAt: "2026-10-26T16:00:00.000Z", autoResume: true },
      }),
      {
        message: "Usage limit reached",
        failureClass: "usage_limit",
        resumesAt: "2026-10-26T16:00:00.000Z",
        autoResume: true,
      },
    );
  });

  test("says which list a removed thread left", () => {
    assert.deepEqual(
      toShellEvent({ kind: "thread.removed", sequence: 4, location: "active", threadId: "t1" }),
      {
        type: "thread.removed",
        sequence: 4,
        threadId: "t1",
        fromArchive: false,
      },
    );
  });

  test("skips repository-metadata refreshes, which are partial snapshots", () => {
    const refresh = {
      ...shellSnapshot(1, [wireProject("p2")]),
      resolvedRepositoryIdentityRoots: ["/home/me/p2"],
    };

    assert.equal(toShellEvent(refresh), null);
  });

  test("skips items the companion does not use", () => {
    assert.equal(toShellEvent({ kind: "synchronized" }), null);
    assert.equal(toShellEvent({ kind: "something.new", sequence: 9 }), null);
  });
});

describe("toProject", () => {
  test("reads the project's setting for new threads and its default model", () => {
    const project = toProject({
      ...wireProject("p1", "joombo"),
      defaultThreadEnvMode: "worktree",
      defaultModelSelection: { instanceId: "codex", model: "gpt-5.6-codex" },
    });

    assert.equal(project.newThreadWorkspace, "new_worktree");
    assert.deepEqual(project.defaultModel, {
      providerInstanceId: "codex",
      model: "gpt-5.6-codex",
      options: [],
    });
  });

  test("an unknown setting or a missing model reads as null", () => {
    const project = toProject({ ...wireProject("p1"), defaultThreadEnvMode: "cloud" });

    assert.equal(project.newThreadWorkspace, null);
    assert.equal(project.defaultModel, null);
  });
});

describe("toAgentRequest", () => {
  const question = {
    id: "q1",
    header: "Base",
    question: "Quelle base ?",
    options: [
      { label: "Postgres", description: "" },
      { label: "SQLite", value: "lite" },
    ],
  };

  test("reads the questions of the request that waits, not of an older one", () => {
    const projection = {
      turnItems: [
        { type: "user_input_request", requestId: "r0", questions: [] },
        { type: "assistant_message", text: "Une question." },
        { type: "user_input_request", requestId: "r1", questions: [question] },
      ],
    };
    assert.deepEqual(toAgentRequest(projection, "r1"), {
      type: "questions",
      questions: [
        {
          id: "q1",
          text: "Quelle base ?",
          options: [
            { label: "Postgres", value: "Postgres" },
            { label: "SQLite", value: "lite" },
          ],
          multiSelect: false,
          allowsFreeAnswer: true,
        },
      ],
    });
  });

  test("reads a permission, and gives null for a request the projection does not hold", () => {
    const projection = {
      turnItems: [
        {
          type: "approval_request",
          requestId: "r1",
          requestKind: "command",
          prompt: "rm -rf dist",
        },
      ],
    };
    assert.deepEqual(toAgentRequest(projection, "r1"), {
      type: "permission",
      permission: "command",
      prompt: "rm -rf dist",
      reason: null,
    });
    assert.equal(toAgentRequest(projection, "r2"), null);
  });
});

test("toRequestResponse sends the answers, or the decision, as T3's respond command", () => {
  const attachments = {
    q2: [{ type: "image", id: "a1", name: "a.jpg", mimeType: "image/jpeg", sizeBytes: 3 } as const],
  };
  const answers = { q1: "Postgres" };
  const command = toRequestResponse("c1", "t1", "r1", { answers, attachments });
  assert.equal(command.type, "runtime-request.respond");
  assert.equal(command.requestId, "r1");
  assert.deepEqual(command.answers, { q1: "Postgres" });
  assert.deepEqual(command.attachmentsByQuestionId, attachments);
  assert.equal(toRequestResponse("c2", "t1", "r1", { decision: "decline" }).decision, "decline");
});
