// The summarizer's text requests as Codex turns, through a fake app-server.

import assert from "node:assert/strict";
import { test } from "node:test";
import { codexResponses } from "../../../../src/adapters/codex-live/codexResponses.ts";
import { FakeClock, settle } from "../../fakePorts.ts";
import { FakeCodexRpc, THREAD } from "./fakes.ts";

const SCHEMA = { type: "object", properties: { short: { type: "string" } } };
const BODY = {
  model: "gpt-6-luna",
  instructions: "Résume.",
  input: "J'ai corrigé les tests.",
  text: { format: { schema: SCHEMA } },
};

function setup() {
  const rpc = new FakeCodexRpc();
  const clock = new FakeClock();
  const responses = codexResponses({
    startAppServer: () => rpc,
    clock,
    acceptedVersions: ["0.163.0"],
  });
  return { rpc, clock, responses };
}

test("answers with the last message of one ephemeral turn, and stops the app-server", async () => {
  const { rpc, responses } = setup();
  const answer = responses.createResponse(BODY);
  await settle();
  for (const text of ["Je lis.", '{"short":"Tests corrigés."}']) {
    rpc.notifyClient("item/completed", { item: { type: "agentMessage", text } });
  }
  rpc.notifyClient("turn/completed", {});

  assert.equal((await answer).body.output[0].content[0].text, '{"short":"Tests corrigés."}');
  assert.equal(rpc.sent("thread/start")[0].ephemeral, true);
  assert.deepEqual(rpc.sent("turn/start"), [
    {
      threadId: THREAD,
      input: [{ type: "text", text: "J'ai corrigé les tests." }],
      outputSchema: SCHEMA,
    },
  ]);
  assert.equal(rpc.closed, true);
});

test("fails and stops the app-server when the turn does not end in 30 s", async () => {
  const { rpc, clock, responses } = setup();
  const answer = responses.createResponse(BODY);
  await settle();
  clock.advance(30_000);

  await assert.rejects(answer, /did not answer the summary in time/);
  assert.equal(rpc.closed, true);
});
