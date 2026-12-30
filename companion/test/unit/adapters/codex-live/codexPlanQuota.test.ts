// The plan quota read through a fake Codex app-server: what is left in the 5-hour window and
// in the week, and when the quota counts as unreadable.

import assert from "node:assert/strict";
import { describe, test } from "node:test";
import { CodexPlanQuota } from "../../../../src/adapters/codex-live/codexPlanQuota.ts";
import { CodexRpcError } from "../../../../src/adapters/codex-live/codexRpc.ts";
import { PlanQuotaError } from "../../../../src/ports/planQuota.ts";
import { FakeClock, settle } from "../../fakePorts.ts";
import { FakeCodexRpc, rateLimits } from "./fakes.ts";

function setup() {
  const rpc = new FakeCodexRpc();
  const clock = new FakeClock();
  const quota = new CodexPlanQuota({
    startAppServer: () => rpc,
    clock,
    acceptedVersions: ["0.163.0"],
  });
  return { rpc, clock, quota };
}

/** The `resetsAt` of the fake limits. */
const FIVE_HOURS_BACK = "2026-10-26T07:33:20.000Z";
const WEEK_BACK = "2026-11-01T02:26:40.000Z";

describe("reading the plan's quota from Codex", () => {
  test("returns the percent left in the 5-hour window and in the week", async () => {
    const { rpc, quota } = setup();
    rpc.limits = rateLimits({ fiveHourUsed: 38, weekUsed: 25 });
    assert.deepEqual(await quota.read(), {
      fiveHourPercentLeft: 62,
      weekPercentLeft: 75,
      fiveHourBackAt: FIVE_HOURS_BACK,
      weekBackAt: WEEK_BACK,
      limitReached: false,
    });
  });

  test("stops the app-server once the quota is read", async () => {
    const { rpc, quota } = setup();
    await quota.read();
    assert.equal(rpc.closed, true);
  });

  test("says a limit is reached when Codex names one", async () => {
    const { rpc, quota } = setup();
    rpc.limits = rateLimits({ fiveHourUsed: 100, reachedType: "rate_limit_reached" });
    assert.equal((await quota.read()).limitReached, true);
  });

  test("says a limit is reached when the plan no longer allows ordinary usage", async () => {
    const { rpc, quota } = setup();
    rpc.limits = rateLimits({ ordinaryUsageAllowed: false });
    assert.equal((await quota.read()).limitReached, true);
  });

  test("says a limit is reached when Codex does not know whether usage is allowed", async () => {
    const { rpc, quota } = setup();
    rpc.limits = rateLimits({ ordinaryUsageAllowed: null });
    assert.equal((await quota.read()).limitReached, true);
  });

  test("a window Codex does not report is left out", async () => {
    const { rpc, quota } = setup();
    const limits = rateLimits({ fiveHourUsed: 10 });
    limits.rateLimitsByLimitId.codex.secondary = null;
    rpc.limits = limits;
    assert.deepEqual(await quota.read(), {
      fiveHourPercentLeft: 90,
      weekPercentLeft: null,
      fiveHourBackAt: FIVE_HOURS_BACK,
      weekBackAt: null,
      limitReached: false,
    });
  });

  test("a plan with a weekly limit only has it in the first window", async () => {
    const { rpc, quota } = setup();
    const limits = rateLimits({ weekUsed: 25 });
    const { codex } = limits.rateLimitsByLimitId;
    codex.primary = codex.secondary;
    codex.secondary = null;
    rpc.limits = limits;
    assert.deepEqual(await quota.read(), {
      fiveHourPercentLeft: null,
      weekPercentLeft: 75,
      fiveHourBackAt: null,
      weekBackAt: WEEK_BACK,
      limitReached: false,
    });
  });

  test("is unreadable on a Codex version that is not pinned", async () => {
    const { rpc, quota } = setup();
    rpc.version = "0.166.0";
    await assert.rejects(quota.read(), { name: "PlanQuotaError", problem: "codex_version" });
    assert.deepEqual(rpc.sent("account/rateLimits/read"), []);
    assert.equal(rpc.closed, true);
  });

  test("a refused read points the operator to codex login", async () => {
    const { rpc, quota } = setup();
    rpc.limits = new CodexRpcError(-32600);
    await assert.rejects(quota.read(), (error: PlanQuotaError) => {
      assert.equal(error.problem, "codex_login");
      assert.match(error.message, /codex answered error -32600/);
      assert.match(error.message, /is `codex login` done for this user\?/);
      return true;
    });
  });

  test("a read OpenAI does not answer is not taken for a missing login", async () => {
    const { rpc, quota } = setup();
    rpc.limits = new CodexRpcError(-32603);
    await assert.rejects(quota.read(), { problem: "codex_silent" });
  });

  test("a read that times out does not point to codex login", async () => {
    const { rpc, clock, quota } = setup();
    rpc.limits = new Promise(() => {});
    const reading = quota.read();
    await settle();
    clock.advance(10_000);
    await assert.rejects(reading, (error: Error) => {
      assert.match(error.message, /did not return the quota in time/);
      assert.doesNotMatch(error.message, /codex login/);
      return true;
    });
  });

  test("is unreadable when Codex fails to read it, and stops the app-server", async () => {
    const { rpc, quota } = setup();
    rpc.limits = new Error("the codex app-server exited");
    await assert.rejects(quota.read(), PlanQuotaError);
    assert.equal(rpc.closed, true);
  });
});
