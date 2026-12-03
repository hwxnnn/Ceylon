// Ceylon agent activity adapter. Lifecycle metadata only; no prompts or tool arguments.
import { mkdirSync, writeFileSync, renameSync, rmSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { createHash } from "node:crypto";

export default function (pi) {
  const root = join(homedir(), "Library/Application Support/Ceylon/AgentActivity");
  const startedAt = Date.now() / 1000 - process.uptime();
  let session, context, heartbeat, working = false;
  const pending = new Set();
  function publish() {
    if (!session) return;
    try {
      mkdirSync(root, { recursive: true, mode: 0o700 });
      const hash = createHash("sha256").update(session).digest("hex");
      const file = join(root, `pi-${process.pid}-${hash}.json`);
      if (!(working && pending.size === 0)) {
        rmSync(file, { force: true });
        return;
      }
      const temporary = `${file}.tmp`;
      writeFileSync(temporary, JSON.stringify({ version: 1, family: "pi", session,
        pid: process.pid, startedAt, updatedAt: Date.now() / 1000,
        working: true }), { mode: 0o600 });
      renameSync(temporary, file);
    } catch { /* Ceylon must never interrupt Pi. */ }
  }
  function stop() {
    clearInterval(heartbeat);
    heartbeat = undefined;
    working = false;
    pending.clear();
    publish();
  }
  function start(ctx) {
    context = ctx;
    const id = ctx.sessionManager.getSessionId();
    if (session !== id) { working = false; publish(); session = id; pending.clear(); }
    if (!heartbeat) {
      heartbeat = setInterval(() => {
        if (!working) return;
        if (context.isIdle()) { working = false; pending.clear(); }
        publish(); // Clear the lease when an older Pi version becomes idle.
      }, 10000);
      heartbeat.unref?.();
    }
  }
  pi.on("session_start", (_event, ctx) => { start(ctx); publish(); });
  pi.on("before_agent_start", (_event, ctx) => { start(ctx); working = true; publish(); });
  pi.on("agent_start", (_event, ctx) => { start(ctx); working = true; publish(); });
  // Settlement is after retries, compaction recovery, and queued follow-up runs.
  pi.on("agent_settled", () => { working = false; pending.clear(); publish(); });
  pi.on("agent_end", (event, ctx) => {
    if (!event.willRetry) setImmediate(() => {
      if (ctx.isIdle()) { working = false; pending.clear(); publish(); }
    });
  });
  pi.on("tool_call", (event) => {
    if (["question", "ask_user", "ask_user_question", "AskUserQuestion"].includes(event.toolName)) {
      pending.add(event.toolCallId ?? event.toolName); publish();
    }
  });
  pi.on("tool_result", (event) => { pending.delete(event.toolCallId ?? event.toolName); publish(); });
  pi.on("session_shutdown", stop);
}
