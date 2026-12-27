// Tests the shipped adapters in isolated VM contexts, without starting an agent or changing its configuration.
import assert from "node:assert/strict";
import * as fs from "node:fs";
import * as os from "node:os";
import * as path from "node:path";
import * as crypto from "node:crypto";
import vm from "node:vm";
import { fileURLToPath } from "node:url";

const project = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const roots = [];
async function load(name) {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), "ceylon-adapter-"));
  roots.push(home);
  const timers = new Set(), immediates = [], clock = { offset: 0 };
  class ShiftedDate extends Date { static now() { return Date.now() + clock.offset; } }
  const context = vm.createContext({ process, console, Date: ShiftedDate, AbortController,
    setInterval(callback) { const timer = { callback, unref() {} }; timers.add(timer); return timer; },
    clearInterval(timer) { timers.delete(timer); },
    setImmediate(callback) { immediates.push(callback); },
  });
  const source = fs.readFileSync(path.join(project, "AgentIntegrations", `${name}.js`), "utf8");
  const module = new vm.SourceTextModule(source, { context });
  const imports = { "node:fs": fs, "node:os": { homedir: () => home }, "node:path": path, "node:crypto": crypto };
  await module.link((name) => {
    const values = imports[name];
    assert.ok(values, `Unexpected adapter import: ${name}`);
    return new vm.SyntheticModule(Object.keys(values), function () {
      for (const [key, value] of Object.entries(values)) this.setExport(key, value);
    }, { context });
  });
  await module.evaluate();
  const directory = path.join(home, "Library/Application Support/Ceylon/AgentActivity");
  return { adapter: module.namespace.default, timers, clock,
    state(session) {
      const records = fs.existsSync(directory) ? fs.readdirSync(directory).filter(f => f.endsWith(".json"))
        .map(f => JSON.parse(fs.readFileSync(path.join(directory, f), "utf8"))) : [];
      return records.find(r => r.session === session);
    },
    heartbeat() { for (const timer of timers) timer.callback(); },
    flush() { while (immediates.length) immediates.shift()(); },
  };
}

try {
  const code = await load("opencode");
  const hooks = await code.adapter.server({});
  const event = async (type, properties) => hooks.event({ event: { type, properties } });
  await event("session.created", { info: { id: "one" } });
  assert.equal(code.state("one"), undefined);
  await event("session.status", { sessionID: "one", status: { type: "busy" }, prompt: "do-not-store" });
  assert.equal(code.state("one").working, true);
  assert.equal(JSON.stringify(code.state("one")).includes("do-not-store"), false);
  await event("permission.asked", { sessionID: "one", id: "permission-1" });
  assert.equal(code.state("one"), undefined);
  await event("session.status", { sessionID: "one", status: { type: "busy" } });
  assert.equal(code.state("one"), undefined, "A status update must not clear a pending permission.");
  await event("question.asked", { sessionID: "one", id: "question-1" });
  await event("permission.replied", { sessionID: "one", requestID: "permission-1" });
  assert.equal(code.state("one"), undefined);
  await event("question.replied", { sessionID: "one", requestID: "question-1" });
  assert.equal(code.state("one").working, true);
  await event("form.created", { form: { sessionID: "one", id: "form-1" } });
  assert.equal(code.state("one"), undefined);
  await event("form.replied", { sessionID: "one", id: "form-1" });
  assert.equal(code.state("one").working, true);
  await event("session.status", { sessionID: "two", status: { type: "retry" } });
  await event("session.idle", { sessionID: "one" });
  code.heartbeat();
  assert.equal(code.state("one"), undefined);
  assert.equal(code.state("two").working, true, "One completed session must not clear another.");
  await event("session.execution.interrupted", { sessionID: "two" });
  assert.equal(code.state("two"), undefined);
  await event("session.execution.started", { sessionID: "three" });
  hooks.dispose();
  assert.equal(code.state("three"), undefined);
  assert.equal(code.timers.size, 0);

  const v2 = await load("opencode");
  let deliver;
  const stream = {
    [Symbol.asyncIterator]() { return this; },
    next() { return new Promise(resolve => { deliver = resolve; }); },
  };
  const cleanup = await v2.adapter.setup({ event: { subscribe({ signal }) {
    signal.addEventListener("abort", () => deliver?.({ done: true }));
    return stream;
  } } });
  deliver({ done: false, value: { type: "session.execution.started", data: { sessionID: "v2" } } });
  await new Promise(setImmediate);
  assert.equal(v2.state("v2").working, true);
  deliver({ done: false, value: { type: "permission.asked", data: { sessionID: "v2", id: "ask" } } });
  await new Promise(setImmediate);
  assert.equal(v2.state("v2"), undefined);
  cleanup();
  await new Promise(setImmediate);
  assert.equal(v2.timers.size, 0);

  const pi = await load("pi");
  const handlers = new Map();
  pi.adapter({ on(name, handler) { handlers.set(name, handler); } });
  assert.equal(pi.timers.size, 0, "Loading a Pi extension must not start background resources.");
  let idle = false, session = "pi-one";
  const ctx = { isIdle: () => idle, sessionManager: { getSessionId: () => session } };
  const emit = (name, event = {}) => handlers.get(name)?.(event, ctx);
  emit("session_start");
  assert.equal(pi.state(session), undefined);
  emit("before_agent_start");
  assert.equal(pi.state(session).working, true);
  emit("agent_end", { willRetry: true });
  pi.flush();
  assert.equal(pi.state(session).working, true);
  emit("tool_call", { toolName: "question", toolCallId: "ask" });
  pi.heartbeat();
  assert.equal(pi.state(session), undefined);
  emit("tool_result", { toolName: "question", toolCallId: "ask" });
  assert.equal(pi.state(session).working, true);
  emit("ui_prompt_start", { kind: "confirm" });
  pi.heartbeat();
  assert.equal(pi.state(session), undefined, "An extension's prompt must not count as work.");
  emit("ui_prompt_end");
  assert.equal(pi.state(session).working, true);
  emit("agent_settled");
  assert.equal(pi.state(session), undefined);
  emit("agent_start");
  session = "pi-two";
  emit("session_start");
  assert.equal(pi.state("pi-one"), undefined);
  emit("agent_start");
  emit("session_shutdown");
  // Pi throws from a context whose session has closed, and an uncaught error would end Pi.
  emit("session_start");
  emit("agent_start");
  emit("agent_end", { willRetry: false });
  emit("session_shutdown");
  ctx.isIdle = () => { throw new Error("This extension ctx is stale"); };
  pi.flush();
  assert.equal(pi.state(session), undefined);
  emit("session_start");
  emit("agent_start");
  pi.heartbeat();
  assert.equal(pi.state(session), undefined, "A closed context must release its lease.");
  emit("session_shutdown");
  assert.equal(pi.state(session), undefined);
  assert.equal(pi.timers.size, 0);
  emit("session_start");
  emit("agent_start");
  idle = true;
  emit("agent_end", { willRetry: false });
  pi.flush();
  assert.equal(pi.state(session), undefined, "Older Pi versions must release without agent_settled.");
  emit("session_shutdown");

  const manifest = JSON.parse(fs.readFileSync(path.join(project, "AgentIntegrations/openclaw.plugin.json"), "utf8"));
  // OpenClaw loads plugins in several modes, and older versions have only the second way to listen.
  for (const [mode, hasSubscriptions] of [["full", true], ["full", false], ["discovery", true], ["setup-only", true]]) {
    const claw = await load("openclaw");
    const subscribers = new Set(), listeners = new Set(), disposers = [];
    assert.equal(claw.adapter.id, manifest.id, "OpenClaw rejects a plugin whose ID differs from its manifest.");
    claw.adapter.register({ registrationMode: mode,
      agent: hasSubscriptions ? { events: { registerAgentEventSubscription: (subscription) => subscribers.add(subscription) } } : undefined,
      runtime: { events: { onAgentEvent(listener) { listeners.add(listener); return () => listeners.delete(listener); } } },
      lifecycle: { onDispose: (dispose) => disposers.push(dispose) } });
    assert.equal(claw.timers.size, 0, "Loading an OpenClaw plugin must not start background work.");
    assert.deepEqual([subscribers.size, listeners.size], { full: hasSubscriptions ? [1, 0] : [0, 1], discovery: [0, 1], "setup-only": [0, 0] }[mode]);
    if (mode === "setup-only") continue;
    const run = (phase, data = {}, runId = "run", stream = "lifecycle") => {
      const event = { runId, stream, data: { phase, ...data } };
      for (const { streams, phases, handle } of subscribers) if (streams.includes(stream) && phases.includes(phase)) handle(event);
      for (const listener of listeners) listener(event);
    };
    const record = (runId = "run") => claw.state(crypto.createHash("sha256").update(runId).digest("hex"));
    run("start");
    assert.equal(record().working, true);
    run("finishing");
    run("start");
    assert.equal(record().working, true, "Only an end or an error finishes a turn, and a retry starts it again.");
    run("waiting-approval", { approvalId: "a", command: "do-not-store" });
    run("waiting-approval", { approvalId: "b" });
    run("approval-resolved", { approvalId: "a" });
    claw.heartbeat();
    assert.equal(record(), undefined, "One answered approval must not hide another.");
    run("approval-resolved", { approvalId: "b" });
    assert.equal(record().working, true);
    run("start", { name: "exec", toolCallId: "command" }, "run", "tool");
    assert.equal(record().working, true);
    run("start", { name: "ask_user", toolCallId: "question" }, "run", "tool");
    assert.equal(record(), undefined);
    run("result", { name: "ask_user", toolCallId: "question" }, "run", "tool");
    assert.equal(record().working, true);
    const sender = "announce:whatsapp:+15551234567";
    run("start", {}, sender);
    assert.equal(JSON.stringify(record(sender)).includes("1555"), false, "A run ID can include a phone number.");
    run("end");
    assert.equal(record(), undefined);
    assert.equal(record(sender).working, true, "One completed run must not clear another.");
    run("error", {}, sender);
    run("error", {}, sender);
    run("approval-resolved", { approvalId: "a" });
    assert.deepEqual([record(), record(sender), claw.timers.size], [undefined, undefined, 0], "Late events must not revive a finished run.");
    run("start");
    claw.clock.offset = 59 * 60 * 1000;
    claw.heartbeat();
    assert.equal(record().working, true);
    claw.clock.offset += 2 * 60 * 1000;
    claw.heartbeat();
    assert.deepEqual([record(), claw.timers.size], [undefined, 0], "A run that lost its end must not count forever.");
    run("result", { name: "exec", toolCallId: "slow" }, "run", "tool");
    assert.equal(record().working, true, "A slow tool can finish after its activity expired.");
    run("waiting-approval", { approvalId: "a" });
    run("start", { name: "ask_user", toolCallId: "q" }, "run", "tool");
    claw.clock.offset += 61 * 60 * 1000;
    claw.heartbeat();
    assert.equal(claw.timers.size, 0);
    run("approval-resolved", { approvalId: "a" });
    assert.equal(record(), undefined, "An unanswered question was forgotten during a long wait.");
    run("result", { name: "ask_user", toolCallId: "q" }, "run", "tool");
    assert.equal(record().working, true);
    claw.clock.offset += 61 * 60 * 1000;
    claw.heartbeat();
    run("end");
    run("result", { name: "exec", toolCallId: "late" }, "run", "tool");
    assert.deepEqual([record(), claw.timers.size], [undefined, 0], "Late events revived a finished run.");
    run("start");
    for (const dispose of disposers) dispose();
    assert.deepEqual([record(), claw.timers.size, listeners.size], [undefined, 0, 0]);
  }
  console.log("OpenCode V1/V2, Pi, and OpenClaw adapter lifecycle checks passed (idle, work, retry, questions, permissions, cancellation, concurrent sessions, shutdown).");
} finally {
  for (const root of roots) fs.rmSync(root, { recursive: true, force: true });
}
