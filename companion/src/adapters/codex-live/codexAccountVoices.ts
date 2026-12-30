// AccountVoices adapter: `account/voiceSettings/read` and `account/voiceSettings/write`, each on a
// short-lived `codex app-server`.

import type { AccountVoices, VoiceList } from "../../ports/accountVoices.ts";
import {
  ANSWER_TIMEOUT_MS,
  type CodexAppServerOptions,
  startPinnedCodex,
  type WireJson,
  withTimeout,
} from "./codexRpc.ts";

export class CodexAccountVoices implements AccountVoices {
  private readonly options: CodexAppServerOptions;

  constructor(options: CodexAppServerOptions) {
    this.options = options;
  }

  async read(): Promise<VoiceList> {
    // The language of the samples.
    const settings = await this.ask("account/voiceSettings/read", { spokenLanguage: "fr" });
    return {
      selected: settings.selected,
      voices: settings.voices.map((option: WireJson) => ({
        id: option.voice,
        name: option.name,
        description: option.description,
        accent: option.accent,
        sampleUrl: option.previewUrl,
      })),
    };
  }

  async choose(id: string): Promise<void> {
    await this.ask("account/voiceSettings/write", { voice: id });
  }

  private async ask(method: string, params: WireJson): Promise<WireJson> {
    const rpc = await startPinnedCodex(this.options);
    try {
      return await withTimeout(
        this.options.clock,
        ANSWER_TIMEOUT_MS,
        rpc.request(method, params),
        "codex did not answer about the voices in time",
      );
    } finally {
      rpc.close();
    }
  }
}
