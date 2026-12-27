// Ceylon agent activity adapter. Lifecycle metadata only; no prompts or tool arguments.
import { mkdirSync, writeFileSync, renameSync, rmSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { createHash } from "node:crypto";

// These tools wait for the user to answer.
const questions = ["ask_user", "secrets"];
// Stop renewing after an hour of silence in case the end event was lost.
const quietLimit = 60 * 60 * 1000;

function monitor() {
  const root = join(homedir(), "Library/Application Support/Ceylon/AgentActivity");
  const startedAt = Date.now() / 1000 - process.uptime();
  const runs = new Map();
  // A slow tool or a long question can still finish. Keep a bounded set without a timer or activity file.
  const quiet = new Map();
  let heartbeat;
  const digest = (text) => createHash("sha256").update(text).digest("hex");
  function publish(id, working) {
    // A run ID can include the address of a chat, such as a phone number.
    const session = digest(id);
    const file = join(root, `openclaw-${process.pid}-${digest(session)}.json`);
    try {
      if (!working) {
        rmSync(file, { force: true });
        return;
      }
      mkdirSync(root, { recursive: true, mode: 0o700 });
      const temporary = `${file}.tmp`;
      writeFileSync(temporary, JSON.stringify({ version: 1, family: "openclaw", session,
        pid: process.pid, startedAt, updatedAt: Date.now() / 1000,
        working: true }), { mode: 0o600 });
      renameSync(temporary, file);
    } catch { /* Ceylon must never interrupt OpenClaw. */ }
  }
  function watch(id, run) {
    runs.set(id, run);
    if (!heartbeat) { heartbeat = setInterval(renew, 10000); heartbeat.unref?.(); }
  }
  function end(id) {
    runs.delete(id);
    publish(id, false);
    if (runs.size === 0) { clearInterval(heartbeat); heartbeat = undefined; }
  }
  function renew() {
    for (const [id, run] of runs) {
      if (Date.now() - run.seen > quietLimit) {
        quiet.set(digest(id), run);
        if (quiet.size > 64) quiet.delete(quiet.keys().next().value);
        end(id);
      } else if (run.pending.size === 0) publish(id, true);
    }
  }
  function wait(id, run, request, waiting) {
    if (waiting) run.pending.add(request); else run.pending.delete(request);
    publish(id, run.pending.size === 0);
  }
  return {
    event({ runId: id, stream, data }) {
      if (typeof id !== "string") return;
      const phase = data?.phase;
      if (stream === "lifecycle" && (phase === "end" || phase === "error")) {
        quiet.delete(digest(id));
        if (runs.has(id)) end(id);
        return;
      }
      // Retries and model fallbacks start the same run again.
      if (stream === "lifecycle" && phase === "start") {
        quiet.delete(digest(id));
        watch(id, { pending: new Set(), seen: Date.now() });
        return publish(id, true);
      }
      const resumed = !runs.has(id);
      const run = runs.get(id) ?? quiet.get(digest(id));
      if (!run || (resumed && stream !== "tool" && phase !== "waiting-approval" && phase !== "approval-resolved")) return;
      if (resumed) {
        quiet.delete(digest(id));
        watch(id, run);
      }
      run.seen = Date.now();
      if (stream === "lifecycle") {
        if (phase === "waiting-approval") wait(id, run, data.approvalId, true);
        else if (phase === "approval-resolved") wait(id, run, data.approvalId, false);
      } else if (stream === "tool" && questions.includes(data?.name)) {
        if (phase === "start") wait(id, run, data.toolCallId, true);
        else if (phase === "result") wait(id, run, data.toolCallId, false);
      } else if (resumed && run.pending.size === 0) publish(id, true);
    },
    dispose() { quiet.clear(); for (const id of [...runs.keys()]) end(id); },
  };
}

export default {
  id: "ceylon-activity",
  name: "Ceylon Activity",
  register(api) {
    const mode = api.registrationMode ?? "full";
    if (mode !== "full" && mode !== "discovery") return;
    const activity = monitor();
    let unsubscribe;
    if (mode === "full" && api.agent?.events?.registerAgentEventSubscription) {
      // OpenClaw removes everything but short scalar fields, so message text and tool arguments never arrive.
      api.agent.events.registerAgentEventSubscription({
        id: "activity", streams: ["lifecycle", "tool"], payload: "metadata",
        phases: ["start", "end", "error", "result", "waiting-approval", "approval-resolved"],
        handle: (event) => activity.event(event),
      });
    } else {
      // The local TUI and "openclaw agent exec" load plugins for discovery, which leaves subscriptions unconnected.
      unsubscribe = api.runtime?.events?.onAgentEvent?.((event) => activity.event(event));
    }
    api.lifecycle?.onDispose?.(() => { unsubscribe?.(); activity.dispose(); });
  },
};
