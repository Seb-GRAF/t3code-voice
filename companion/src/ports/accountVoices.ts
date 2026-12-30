// The voices of the ChatGPT plan. The one that speaks is a setting of the account, not of a call:
// the ChatGPT app changes the same one.

export interface AccountVoice {
  id: string;
  name: string;
  /** In English, as the account gives them. */
  description: string | null;
  accent: string | null;
  /** The public address of a few seconds of this voice, in French. */
  sampleUrl: string | null;
}

export interface VoiceList {
  /** The id of the voice that speaks. */
  selected: string;
  voices: AccountVoice[];
}

export interface AccountVoices {
  /** Throws when the account cannot be read. */
  read(): Promise<VoiceList>;
  /** Changes the voice of the account. Throws when the account refuses it. */
  choose(id: string): Promise<void>;
}
