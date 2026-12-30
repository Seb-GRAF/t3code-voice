// PushSender adapter on Apple's push service (APNs), with no relay in between: one HTTP/2
// request for each paired iPhone, signed with the token key of the user's Apple team.

import { sign } from "node:crypto";
import { connect } from "node:http2";
import type { Clock } from "../../ports/clock.ts";
import type { ApnsKey } from "../../ports/configStore.ts";
import type { PairedDevice, PushAddress } from "../../ports/deviceAuth.ts";
import type { PushNotification, PushSender } from "../../ports/pushSender.ts";

/** For an app that Xcode installed: its `aps-environment` is "development". */
export const APNS_DEVELOPMENT_URL = "https://api.sandbox.push.apple.com";

export interface ApnsPushSenderOptions {
  url: string;
  key: ApnsKey;
  loadDevices(): Promise<PairedDevice[]>;
  clock: Clock;
}

/** Apple refuses a token older than an hour, and a new one more than every 20 minutes. */
const TOKEN_LIFE_MS = 50 * 60_000;

const ANSWER_TIMEOUT_MS = 10_000;

const STATES: Record<PushNotification["state"], string> = {
  completed: "C'est plié.",
  failed: "A échoué.",
  waiting_for_input: "Coince et compte sur toi.",
  waiting_for_approval: "Demande une autorisation.",
};

/** The reason is in the name: it is all the log shows of an error. */
class ApnsError extends Error {
  constructor(reason: string) {
    super(reason);
    this.name = `ApnsError: ${reason}`;
  }
}

export class ApnsPushSender implements PushSender {
  private readonly options: ApnsPushSenderOptions;
  private token = { value: "", issuedAt: Number.NEGATIVE_INFINITY };

  constructor(options: ApnsPushSenderOptions) {
    this.options = options;
  }

  async send({ threadId, spokenName, project, state }: PushNotification): Promise<void> {
    const devices = await this.options.loadDevices();
    const addresses = devices.flatMap(({ revokedAt, push }) =>
      revokedAt === null && push !== undefined ? [push] : [],
    );
    if (addresses.length === 0) throw new ApnsError("no paired iPhone allows notifications");
    const title = project === null ? spokenName : `${spokenName} · ${project}`;
    const payload = JSON.stringify({
      aps: { alert: { title, body: STATES[state] }, sound: "default" },
      threadId,
    });
    await Promise.all(addresses.map((address) => this.post(address, payload)));
  }

  private post({ token, topic }: PushAddress, payload: string): Promise<void> {
    return new Promise((resolve, reject) => {
      const session = connect(this.options.url);
      session.on("error", reject);
      session.setTimeout(ANSWER_TIMEOUT_MS, () => session.destroy(new ApnsError("no answer")));
      const request = session.request({
        ":method": "POST",
        ":path": `/3/device/${token}`,
        authorization: `bearer ${this.currentToken()}`,
        "apns-topic": topic,
        "apns-push-type": "alert",
      });
      let status: number | undefined;
      let answer = "";
      request.setEncoding("utf8");
      request.on("response", (headers) => {
        status = headers[":status"];
      });
      request.on("data", (chunk: string) => {
        answer += chunk;
      });
      request.on("error", reject);
      request.on("close", () => {
        session.close();
        if (status === 200) resolve();
        else reject(new ApnsError(`${status} ${answer}`));
      });
      request.end(payload);
    });
  }

  /** The signed token (a JWT) that proves the key: a secret, never logged. */
  private currentToken(): string {
    const now = this.options.clock.now();
    if (now - this.token.issuedAt >= TOKEN_LIFE_MS) {
      const { keyId, teamId, privateKey } = this.options.key;
      const claims = [
        { alg: "ES256", kid: keyId },
        { iss: teamId, iat: Math.floor(now / 1000) },
      ];
      const unsigned = claims
        .map((part) => Buffer.from(JSON.stringify(part)).toString("base64url"))
        .join(".");
      const signature = sign("sha256", Buffer.from(unsigned), {
        key: privateKey,
        dsaEncoding: "ieee-p1363",
      });
      this.token = { value: `${unsigned}.${signature.toString("base64url")}`, issuedAt: now };
    }
    return this.token.value;
  }
}
