#!/usr/bin/env node
// Composition root: the only place that picks the real adapters and plugs them into the
// ports. Everything else depends on the ports.

import { join } from "node:path";
import { APNS_DEVELOPMENT_URL, ApnsPushSender } from "./adapters/apns/apnsPushSender.ts";
import { runCli } from "./adapters/cli/cli.ts";
import { startCodexAppServer } from "./adapters/codex-live/appServer.ts";
import { CodexAccountVoices } from "./adapters/codex-live/codexAccountVoices.ts";
import { CodexLiveEngine } from "./adapters/codex-live/codexLiveEngine.ts";
import { CodexPlanQuota } from "./adapters/codex-live/codexPlanQuota.ts";
import { codexResponses } from "./adapters/codex-live/codexResponses.ts";
import { DEFAULT_CODEX_VERSIONS } from "./adapters/codex-live/compatibility.ts";
import { defaultConfigDir, FileConfigStore } from "./adapters/config/fileConfigStore.ts";
import { OpaqueTokenAuth } from "./adapters/device-auth/opaqueTokenAuth.ts";
import { GptLiveEngine } from "./adapters/gpt-live/gptLiveEngine.ts";
import { openAiTransport } from "./adapters/gpt-live/openAiTransport.ts";
import { startHttpApi } from "./adapters/http/httpApi.ts";
import { diskImageFiles } from "./adapters/image-files/diskImageFiles.ts";
import { LogPushSender } from "./adapters/log-push/logPushSender.ts";
import { OpenAiSummarizer } from "./adapters/openai-summarizer/openAiSummarizer.ts";
import { openAiResponsesTransport } from "./adapters/openai-summarizer/openAiTransport.ts";
import { WebSocketT3Connector } from "./adapters/t3-websocket/connector.ts";
import {
  SqliteTaskRegistry,
  TASK_REGISTRY_FILE,
} from "./adapters/task-registry/sqliteTaskRegistry.ts";
import { systemClock } from "./core/clock.ts";
import { DevicePairing } from "./core/pairing.ts";

// `t3-voice status | head` closes stdout early; that is not an error.
process.stdout.on("error", (error: NodeJS.ErrnoException) => {
  if (error.code === "EPIPE") process.exit(0);
  throw error;
});

/** The quickest Codex model that writes good summaries: about 4 s for one. */
const CODEX_SUMMARY_MODEL = "gpt-6-luna";

const configDir = defaultConfigDir();
const store = new FileConfigStore(configDir);
const auth = new OpaqueTokenAuth(store);

process.exitCode = await runCli(process.argv.slice(2), {
  store,
  t3: new WebSocketT3Connector(),
  startServer: (options) =>
    startHttpApi({ ...options, auth, devicePairing: new DevicePairing({ store, auth }) }),
  voiceEngine: ({ apiKey, ...settings }) =>
    new GptLiveEngine({ transport: openAiTransport(apiKey), clock: systemClock, ...settings }),
  // Codex runs on the login of the user the service runs as (`codex login`).
  codexVoice: ({ model, reasoningEffort, acceptedVersions = DEFAULT_CODEX_VERSIONS }) => {
    const appServer = { startAppServer: startCodexAppServer, clock: systemClock, acceptedVersions };
    return {
      engine: new CodexLiveEngine({
        ...appServer,
        threadModel: model,
        threadReasoningEffort: reasoningEffort,
      }),
      quota: new CodexPlanQuota(appServer),
      voices: new CodexAccountVoices(appServer),
      summarizer: new OpenAiSummarizer({
        transport: codexResponses(appServer),
        model: CODEX_SUMMARY_MODEL,
      }),
    };
  },
  summarizer: ({ apiKey, model }) =>
    new OpenAiSummarizer({ transport: openAiResponsesTransport(apiKey), model }),
  pushSender: ({ key, log }) =>
    key === null
      ? new LogPushSender(log)
      : new ApnsPushSender({
          url: APNS_DEVELOPMENT_URL,
          key,
          loadDevices: () => store.loadDevices(),
          clock: systemClock,
        }),
  openTaskRegistry: () => SqliteTaskRegistry.open(join(configDir, TASK_REGISTRY_FILE)),
  imageFiles: diskImageFiles,
});
