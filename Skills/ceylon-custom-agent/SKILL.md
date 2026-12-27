---
name: ceylon-custom-agent
description: Write a custom agent script for Ceylon, the macOS app that keeps a Mac awake, and add it to Ceylon. Use when the user wants Ceylon to detect a coding agent or other tool it doesn't support, or to fix a custom agent script.
---

# Ceylon custom agents

Ceylon's Auto Mode keeps the Mac awake while an agent is working. A custom agent is a name and a short script that says whether that agent is working right now.

Ceylon already detects Codex, Claude Code, Cursor, Antigravity, OpenCode, Pi, OpenClaw, and Hermes Agent. Don't write scripts for those unless the user asks.

## Commands

```sh
CEYLON=/Applications/Ceylon.app/Contents/MacOS/Ceylon
"$CEYLON" --test-agent script.sh             # run the script once, as Ceylon would
"$CEYLON" --add-agent "Agent Name" script.sh # test it, then add it to Ceylon
```

- Both print `Working.` and exit 0, print `Idle.` and exit 1, or print an error and exit 2. Exit 1 isn't a failure.
- Adding an agent with the same name replaces its script.
- If Ceylon is somewhere else, find it with `mdfind "kMDItemCFBundleIdentifier == 'com.hwxnnn.ceylon'"`.
- Run these outside any sandbox. They need to see other processes and write to `~/Library/Application Support/Ceylon`.
- Always add scripts this way. Editing Ceylon's preferences doesn't work while it's open.

## Script rules

- Exit 0 while the agent is working, 1 while it's idle, closed, or waiting for the user. Anything else is an error.
- Ceylon runs it every 10 seconds and stops it after 5, so keep it fast. Only read local state. Don't change files, use the network, or start the agent.
- Any language works, set by the first line. Prefer `/bin/sh` and tools that come with macOS.
- It starts in the home folder without the user's shell profile. `HOME`, `USER`, `LOGNAME`, `SHELL`, `TMPDIR`, and `PATH` are the same in a test and in Auto Mode. `PATH` has `~/.local/bin`, Homebrew, and the system folders.
- Apart from `SSH_AUTH_SOCK`, no other variable reaches it, even one you or the user exported. If a variable sets the agent's folder, write the folder's actual path in the script.
- It must exit 1, without an error, when the agent isn't installed or its files don't exist yet.

## Steps

1. **Find a signal.** Look at how the agent runs and what it writes on this Mac. Use the first of these that exists:
   1. A status file, socket, or command that says whether it's working.
   2. A session file or log that changes while it works.
   3. A child process that exists only while it works.

   Being open isn't enough, because an idle agent would keep the Mac awake. If that's all there is, tell the user to add it under Apps or Commands in Ceylon's settings instead.
2. **Write the script** to a temporary file. This one counts an agent as working while it's open and a session file changed in the last minute:

   ```sh
   #!/bin/sh
   pgrep -axq my-agent || exit 1
   find ~/.my-agent/sessions -type f -mtime -60s 2>/dev/null | grep -q .
   ```

   Keep the `-a`. Without it, `pgrep` skips the processes that started it, so a test run by the agent itself would say idle.

   Agents that run on Node or Python show up as `node` or `python3`, so match their arguments instead, as in `pgrep -afq '^[^ ]*node [^ ]*/my-agent'`. Start the pattern with `^` and the program's name. A looser one also matches the command you run the test with, so it would say a closed agent is working.
3. **Test it** with `--test-agent` while the agent is idle and while it's working. If you can't start work in the agent yourself, ask the user to. If you're the agent being detected, you're working whenever you run a test, so ask the user to run the command in Terminal once you're idle. Say so if you could only test one state.
4. **Add it** with `--add-agent`, using the agent's usual name. Show the user the script and what it checks. Pass on anything else the command prints, such as agent detection being off.
