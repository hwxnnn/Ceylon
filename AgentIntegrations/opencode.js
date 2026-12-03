// Ceylon agent activity adapter. Lifecycle metadata only; no prompts or tool arguments.
import { mkdirSync, writeFileSync, renameSync, rmSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { createHash } from "node:crypto";

function monitor() {
  const root = join(homedir(), "Library/Application Support/Ceylon/AgentActivity");
  const startedAt = Date.now() / 1000 - process.uptime();
  const sessions = new Map();
  function publish(session, state) {
    try {
      mkdirSync(root, { recursive: true, mode: 0o700 });
      const hash = createHash("sha256").update(session).digest("hex");
      const file = join(root, `opencode-${process.pid}-${hash}.json`);
      if (!(state.busy && state.pending.size === 0)) {
        rmSync(file, { force: true });
        return;
      }
      const temporary = `${file}.tmp`;
      writeFileSync(temporary, JSON.stringify({ version: 1, family: "opencode", session,
        pid: process.pid, startedAt, updatedAt: Date.now() / 1000,
        working: true }), { mode: 0o600 });
      renameSync(temporary, file);
    } catch { /* Keep the agent running if Ceylon's state directory is unavailable. */ }
  }
  function event(event) {
    const p = event.properties ?? event.data ?? event;
    const session = p.sessionID ?? p.sessionId ?? p.form?.sessionID ?? p.info?.id;
    if (typeof session !== "string") return;
    const state = sessions.get(session) ?? { busy: false, pending: new Set() };
    switch (event.type) {
      case "session.status": state.busy = ["busy", "retry"].includes(p.status?.type); break;
      case "session.execution.started": state.busy = true; break;
      case "session.idle": case "session.error": case "session.deleted":
      case "session.execution.succeeded": case "session.execution.failed": case "session.execution.interrupted":
        state.busy = false; state.pending.clear(); break;
      case "permission.asked": case "question.asked": case "form.created":
        state.pending.add(p.id ?? p.requestID ?? p.formID ?? p.form?.id ?? event.type.split(".")[0]); break;
      case "permission.replied": case "question.replied": case "question.rejected":
      case "form.replied": case "form.cancelled":
        state.pending.delete(p.id ?? p.requestID ?? p.formID ?? event.type.split(".")[0]); break;
      default: return;
    }
    sessions.set(session, state);
    publish(session, state);
    if (!state.busy && state.pending.size === 0) sessions.delete(session);
  }
  const heartbeat = setInterval(() => {
    for (const [session, state] of sessions) publish(session, state);
  }, 10000);
  heartbeat.unref?.();
  return { event, dispose() {
    clearInterval(heartbeat);
    for (const [session, state] of sessions) { state.busy = false; publish(session, state); }
    sessions.clear();
  } };
}

// The documented dual server/setup shape supports both OpenCode V1 and V2.
export default {
  id: "com.ceylon.activity",
  async setup(ctx) {
    const activity = monitor();
    const controller = new AbortController();
    void (async () => {
      try {
        for await (const event of ctx.event.subscribe({ signal: controller.signal })) activity.event(event);
      } catch { /* Unload/connection shutdown stops the local lease. */ }
      finally { activity.dispose(); }
    })();
    return () => { controller.abort(); activity.dispose(); };
  },
  async server() {
    const activity = monitor();
    return { event: async ({ event }) => activity.event(event), dispose: () => activity.dispose() };
  },
};
