// Confirmations on their own, for what the voice session tests cannot reach.

import assert from "node:assert/strict";
import { describe, test } from "node:test";
import { Confirmations } from "../../../src/core/confirmations.ts";
import { FakeClock } from "../fakePorts.ts";

describe("Confirmations", () => {
  test("a question asked after the session ended is refused and holds nothing", () => {
    const clock = new FakeClock();
    const opened: boolean[] = [];
    const confirmations = new Confirmations(clock, (open) => opened.push(open));
    confirmations.close();

    const result = confirmations.ask({
      tool: "start_task",
      readBack: {},
      run: async () => ({ result: {} }),
    });

    assert.deepEqual(result, { error: "session_closed" });
    assert.deepEqual(opened, []);
    assert.equal(clock.pendingTimers(), 0);
  });

  test("a code sent as a number keeps its leading zeros: 472 answers « 0472 »", async () => {
    const clock = new FakeClock();
    const confirmations = new Confirmations(
      clock,
      () => {},
      () => "0472",
    );
    let ran = false;
    confirmations.ask({
      tool: "start_task",
      readBack: {},
      run: async () => {
        ran = true;
        return { result: {} };
      },
    });
    confirmations.assistantSpoke();
    confirmations.heard("oui");
    clock.advance(1_000);

    const taken = await confirmations.take("start_task", 472);

    assert.equal(taken.kind, "confirmed");
    if (taken.kind === "confirmed") await taken.run();
    assert.equal(ran, true);
  });

  test("a word sent as a code is not the code « 0000 »", async () => {
    const clock = new FakeClock();
    const confirmations = new Confirmations(
      clock,
      () => {},
      () => "0000",
    );
    confirmations.ask({ tool: "start_task", readBack: {}, run: async () => ({ result: {} }) });

    const taken = await confirmations.take("start_task", "oui");

    assert.deepEqual(taken, {
      kind: "refused",
      result: { error: "invalid_confirmation" },
      why: "invalid_confirmation: wrong_code",
    });
  });

  test("a « non » closes the question: a later « oui » cannot turn it into a yes", async () => {
    const clock = new FakeClock();
    const opened: boolean[] = [];
    const confirmations = new Confirmations(clock, (open) => opened.push(open));
    const asked = confirmations.ask({
      tool: "interrupt_task",
      readBack: {},
      run: async () => ({ result: {} }),
    });
    confirmations.assistantSpoke();

    confirmations.heard("non");
    clock.advance(2_000);
    confirmations.heard("oui");

    assert.deepEqual(opened, [true, false]);
    assert.equal(clock.pendingTimers(), 0);
    const taken = await confirmations.take("interrupt_task", asked.confirmation as string);
    assert.deepEqual(taken, {
      kind: "refused",
      result: { error: "not_confirmed" },
      why: "not_confirmed",
    });
  });

  describe("the answer is a yes only when all of it is", () => {
    function askedQuestion() {
      const clock = new FakeClock();
      const confirmations = new Confirmations(clock, () => {});
      const asked = confirmations.ask({
        tool: "interrupt_task",
        readBack: {},
        run: async () => ({ result: {} }),
      });
      confirmations.assistantSpoke();
      return {
        confirmations,
        answer: (...pieces: string[]) => {
          for (const piece of pieces) confirmations.heard(piece);
          clock.advance(1_000);
        },
        judge: async () =>
          (await confirmations.take("interrupt_task", asked.confirmation as string)).kind,
      };
    }

    for (const said of [
      "oui",
      "Oui.",
      "ouais vas-y",
      "oui c'est bon",
      "ok fais-le",
      "d'accord",
      "oui oui",
      "oui merge",
      "Euh… oui, vas-y, lance-la.",
      "C'est bon, ok",
      "Oui, tu peux y aller, merci",
      "ah oui, je veux bien",
      "Oui, pas de souci",
    ]) {
      test(`« ${said} » is a yes`, async () => {
        const { answer, judge } = askedQuestion();
        answer(said);
        assert.equal(await judge(), "confirmed");
      });
    }

    for (const said of [
      "D'accord avec quoi ?",
      "d'accord avec quoi",
      "Et là tu vas faire quoi ?",
      "et là tu vas faire quoi",
      "oui, juste pour les tests",
      "oui si les tests passent",
      "ok c'est quoi la commande",
      "oui et après tu merges",
      "oui la deuxième",
      "oui mais pas de push",
      "Oui ?",
      "c'est bon",
    ]) {
      test(`« ${said} » is not a yes`, async () => {
        const { answer, judge } = askedQuestion();
        answer(said);
        assert.equal(await judge(), "refused");
      });
    }

    test("a yes cut into pieces is still one, and so is its condition", async () => {
      const yes = askedQuestion();
      yes.answer("D'", "acc", "ord, v", "as-", "y");
      assert.equal(await yes.judge(), "confirmed");

      const withCondition = askedQuestion();
      withCondition.answer("oui");
      withCondition.answer(", juste", " pour les tests");
      assert.equal(await withCondition.judge(), "refused");
    });

    test("once the assistant reacted to an unclear answer, a clear « oui » is a yes", async () => {
      const { confirmations, answer, judge } = askedQuestion();
      answer("D'accord avec quoi ?");
      confirmations.assistantSpoke();
      answer("oui");
      assert.equal(await judge(), "confirmed");
    });

    test("a condition said after the assistant took the « oui » still counts", async () => {
      const { confirmations, answer, judge } = askedQuestion();
      answer("oui");
      confirmations.assistantSpoke();
      answer(" juste pour les tests");
      assert.equal(await judge(), "refused");
    });
  });
});
