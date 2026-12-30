// The voices of the account, read and changed through a fake Codex app-server.

import assert from "node:assert/strict";
import { describe, test } from "node:test";
import { CodexAccountVoices } from "../../../../src/adapters/codex-live/codexAccountVoices.ts";
import { FakeClock } from "../../fakePorts.ts";
import { FakeCodexRpc } from "./fakes.ts";

function setup() {
  const rpc = new FakeCodexRpc();
  const voices = new CodexAccountVoices({
    startAppServer: () => rpc,
    clock: new FakeClock(),
    acceptedVersions: ["0.163.0"],
  });
  return { rpc, voices };
}

describe("the voices of the ChatGPT account", () => {
  test("gives each one with its French sample, then stops the app-server", async () => {
    const { rpc, voices } = setup();
    const previewUrl = "https://persistent.oaistatic.com/voice/previews/aube.fr.m4a";
    rpc.voiceSettings = {
      selected: "aube",
      voices: [
        { voice: "aube", name: "Aube", description: "French female", accent: "French", previewUrl },
      ],
    };

    assert.deepEqual(await voices.read(), {
      selected: "aube",
      voices: [
        {
          id: "aube",
          name: "Aube",
          description: "French female",
          accent: "French",
          sampleUrl: previewUrl,
        },
      ],
    });
    assert.deepEqual(rpc.requests.at(-1)?.params, { spokenLanguage: "fr" });
    assert.equal(rpc.closed, true);
  });

  test("changes the voice of the account", async () => {
    const { rpc, voices } = setup();
    await voices.choose("aube");
    assert.deepEqual(rpc.requests.at(-1), {
      method: "account/voiceSettings/write",
      params: { voice: "aube" },
    });
    assert.equal(rpc.closed, true);
  });
});
