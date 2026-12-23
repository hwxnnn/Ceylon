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
  const timers = new Set(), immediates = [];
  const context = vm.createContext({ process, console, Date, AbortController,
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
  return { adapter: module.namespace.default, timers,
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
  console.log("OpenCode V1/V2 and Pi adapter lifecycle checks passed (idle, work, retry, questions, permissions, cancellation, concurrent sessions, shutdown). ");
} finally {
  for (const root of roots) fs.rmSync(root, { recursive: true, force: true });
}
