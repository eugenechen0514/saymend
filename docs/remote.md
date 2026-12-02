# Remote: let Claude Code on an SSH host use this Mac's Saymend

English | [繁體中文](remote_tw.md)

When Claude Code runs on a host you reach over SSH (Linux works too), the saymend-voice mod runs a client on that host, which goes back through SSH to dictate and read aloud on this Mac:

```
Remote  Claude Code (mod) ──▶ ~/.saymend-remote/bin/saymend, bin/say (client)
                                  │ unix socket: ~/.saymend-remote/bridge.sock
                                  ▼
        ═══════════════ ssh -R (set up by Saymend.app, reconnects on drop) ═══════════════
                                  ▼
Mac     Saymend.app: one bridge socket per host ──▶ control interface (same as the saymend CLI), reading aloud (Settings › 朗讀)
```

Connecting, installing the client, and reconnecting are all managed in Saymend.app under **Settings › Remote** (遠端). The Mac side no longer needs python3 or a terminal window.

## 1. The Remote settings tab

- **Add a host**:
  - Pick from `~/.ssh/config`: a drop-down lists the Host aliases, with `user@hostname:port` as the subtitle. Hosts with wildcards (`*`, `?`) or negation (`!`) aren't listed. `Include` is followed, with relative paths resolved against `~/.ssh`. The actual connection settings are resolved by `ssh -G <alias>`, so `Include` and `Match` work exactly as in your config.
  - Or type host, port and user by hand. Anything left blank follows ssh's own config.
- **Per host**:
  - A connect switch.
  - Status: not connected / connecting / connected / reconnecting, plus the last error.
  - **Test**: when connected, asks for status once from the remote host through the bridge. When not connected, it temporarily installs the client, sets up the forward, asks once, and tears it down again.
  - **Connect when the app starts**.
  - **Remove the remote client**: disconnects first if connected.
  - **Remove host**: only removes it from the list. Remove the remote client first if you want it gone from the host.
- **Once connected**, two lines are shown (using the remote host's actual home directory) with a one-click copy button. Run them once in the remote Claude Code; the setting sticks:

  ```
  /saymend bin /home/alice/.saymend-remote/bin/saymend
  /saymend speaker /home/alice/.saymend-remote/bin/say
  ```

- The list lives in the app's settings (`remoteHosts`) and holds only connection parameters — **no passwords, no keys**.

Requirements:

- Mac: `ssh` must log in to the host without a password prompt (keys or ssh-agent; Saymend never asks for a password). For a host you've never connected to, `ssh` to it once in a terminal to accept its host key.
- Remote: `python3` (3.8+). `sshd` must allow unix-socket forwarding (`AllowStreamLocalForwarding`, allowed by default).

## 2. Interfaces that must not change (the mod depends on them)

- Client location: `~/.saymend-remote/bin/saymend` and `~/.saymend-remote/bin/say`. Both are symlinks to the same `~/.saymend-remote/saymend_remote.py`.
  - `saymend …`: arguments go unchanged to the Mac's `saymend` CLI; stdout, stderr and the exit code come back unchanged (output contract: [control-interface.md](control-interface.md)).
  - `say [-v voice] [text]`: reads stdin when no text is given (same as macOS `say`), and speaks with the provider chosen in Settings › 朗讀 (Read aloud) on the Mac. `saymend say …` does the same (the mod uses it when `speaker` isn't set), except that when the Mac can't be reached it exits 3, following the `saymend` CLI contract.
- When the Mac can't be reached (remote connection off, SSH dropped), the client exits 3:
  - `status --json` prints `{"v":1,"app":"not_running","message":"連不上 Mac：…"}`.
  - Other `--json` commands print `{"v":1,"type":"error","code":"unreachable","message":"…"}`.
  - `say` exits 1 and prints `say: 連不上 Mac：…` to stderr.
- A client that disconnects midway (killed, SSH dropped) = cancel: the matching dictation on the Mac is discarded and the microphone is closed.
- Whitelist (section 4): only fixed requests are accepted; nothing else is run on the remote's behalf.

The client's source is `Resources/remote/saymend_remote.py` in this repo. Packaging puts it in `Saymend.app/Contents/Resources/remote/`, and the app installs it on the host on every connect, so updating the app updates the remote client too. The file holds only the client; the Mac side lives in the app. For its history, see section 7.

## 3. Wire format (remote client ⇄ bridge)

This repo is the source of truth: the bridge side is `Sources/SaymendCore/Remote/RemoteBridgeProtocol.swift`, and the client side is `Resources/remote/saymend_remote.py`. Change both together when the format changes; the app reinstalls the client on every connect, so the two never stay out of step for long.

- Unix socket, NDJSON, UTF-8. One request per connection (the first line):
  - `{"v":1,"cmd":"saymend","args":["dictate","--json","--silence-ms","1500"]}`
  - `{"v":1,"cmd":"say","voice":"Meijia","text":"…"}` (`voice` may be omitted or `null`)
- Replies: any number of `{"out":"…"}` and `{"err":"…"}` lines, then a final `{"exit":N}`. `saymend` output is one frame per line, each including its trailing `\n`.
- Rejection (version mismatch, not whitelisted, malformed): `{"err":"saymend-remote: <reason>\n"}`, then `{"exit":2}`.
- The request line is limited to 256 KiB and must arrive within 10 seconds. `say` text beyond 8000 characters is truncated.
- The client closing the connection = cancel.

## 4. Whitelist

Defined by `RemoteBridgeProtocol.validateSaymendArgs`; only the subcommands and arguments the saymend-voice mod uses are allowed:

| Request | Accepted arguments |
|---|---|
| `saymend status` | `--json` |
| `saymend stop` / `cancel` / `--version` | `--json` |
| `saymend events` | `--json`, `--presence <tag>` / `--presence=<tag>` (tag is `[a-z0-9_-]{1,32}`) |
| `saymend dictate` | `--json`, `--polish`, and `--max-seconds` / `--silence-ms` / `--no-speech-seconds` followed by a number (ASCII digits only, `N` or `N.N`; `--flag=N` also works) |
| `say` | `voice`: letters, digits, underscore, space and `.()-`, 1–64 characters, not starting with `-`; the text goes through stdin |

Any other subcommand or argument is rejected and never reaches the control interface.

## 5. Security

- **Only connect to hosts you trust, and don't use shared accounts.** While a connection is on, any program running under the same account on the remote host (and that host's root) can make this Mac dictate and get the text back, or make it read text aloud. The settings tab says this too.
- No passwords or keys are stored. Saymend always runs the system `/usr/bin/ssh` with your own `~/.ssh/config`, ssh-agent and keys. Every call adds `-o BatchMode=yes`, so it never hangs on a password prompt; the reason for an authentication failure is shown on that host's row. The destination always follows `--`, so a host name can never be taken as an ssh option. SSH is the only supported method for now.
- A dictation triggered remotely shows "遠端 <host> 聽寫中｜Esc 取消" (remote <host> dictating | Esc to cancel) in the HUD, distinct from the local "CLI 聽寫中" (CLI dictating). The History tab's App column shows "遠端 <host>（saymend）".
  - This works because each host has its own local socket, and requests enter through an in-app control connection that is tagged with the host name.
  - The tag is created only inside the app. Connections that come in through `control.sock` from outside processes never carry an origin, so it can't be spoofed.
- Sockets and permissions:
  - The Mac bridge socket is `~/Library/Application Support/Saymend/remote/<id>.sock`, mode 0600, in a 0700 directory. The connecting peer's uid must be your own.
  - The remote `~/.saymend-remote` is 0700; sshd creates the socket there.
  - No TCP port is opened on the remote host.
- The log (`log stream --predicate 'subsystem == "io.saymend.app" AND category == "remote"'`) holds only command names, character counts for text read aloud, and exit codes — **never dictated text or the text read aloud**.
- Turning a switch off or quitting Saymend:
  - ssh exits, the bridge socket is removed, and every in-flight remote request is cut.
  - An in-flight remote dictation is cancelled and the microphone closed.
  - If the app crashes, the leftover ssh is cleaned up on the next launch. The app records both the pid and the process start time and acts only when both match, so a process that reused the pid is never killed.

## 6. Implementation notes

- **The bridge handles requests inside the app**; it does not run the bundled `saymend` helper. Why:
  1. The output can't drift: a `saymend` request runs the same `CLIRunner` in-process, so output and exit codes come from the same code as the CLI. It connects to the control interface through a socketpair from `ControlServer.connectInProcess(origin:)`, using the same protocol and handler.
  2. The origin tag can't be spoofed: the connection carries the host name, which is how the HUD and History can label remote sources. Running the helper would need either a wire-protocol extension that lets an external process declare its own origin (spoofable), or pid matching.
  3. No extra process to start, and no dependence on the helper being present in the bundle.
  4. Cancelling reuses an already-tested path: client disconnect → `CLIRunner.interrupt()`. For dictate this asks the app to cancel on the same connection, just like the CLI on SIGINT. If the app doesn't confirm within 2 seconds, the control connection is cut, and the app cancels because of the disconnect.
  - `say` goes to the app's speech service (`SpeechService`, shared with `saymend say`), which uses the provider chosen in Settings › 朗讀 (Read aloud). With the system voice it runs `/usr/bin/say` (text via stdin), so voices and behaviour match macOS `say`, and a failure brings back `say`'s stderr and exit code. When a cloud provider fails, the system voice reads the rest, an extra `{"err":"say: <reason>，改用系統語音\n"}` frame is sent, and it still exits 0. Client disconnect = cancel: playback stops, HTTP requests are cancelled, and the `say` process gets SIGTERM, then SIGKILL after 3 seconds.
- **ssh commands** (`<common>` is `-o BatchMode=yes -o ConnectTimeout=15 -o ControlMaster=no`, plus `-p` / `-l` for manual hosts):
  - Install: `ssh <common> -- <host> "sh -c '<install steps>'"`, with the client file sent on stdin. The install steps (`RemoteClientInstall.installScript`): create the 0700 directory, write the client, create the two symlinks, remove a leftover `bridge.sock`, and report `$HOME` or a missing python3.
  - Forward: `ssh <common> -o ControlPath=none -N -T -o ExitOnForwardFailure=yes -o ServerAliveInterval=15 -o ServerAliveCountMax=3 -R <remote home>/.saymend-remote/bridge.sock:<local socket> -- <host>`
  - Check: `ssh <common> -- <host> '<remote home>/.saymend-remote/bin/saymend' status --json`, up to 5 times, 1 second apart.
  - Uninstall: `ssh <common> -- <host> "sh -c '<uninstall steps>'"`. The directory is kept if it holds other files.
- **Reconnecting**: when the forward drops, the cycle starts again from install. The wait starts at 2 seconds and doubles up to 30; a connection that lasted more than 60 seconds resets it to 2. These errors won't go away by retrying, so the host stops at "not connected", the switch turns off, and the reason is shown:
  - Authentication failure (`Permission denied`, `Too many authentication failures`). Retrying with a wrong key could also trip fail2ban on the host.
  - Unconfirmed host key (`Host key verification failed`).
  - No python3 on the host.
  - A remote home directory that can't be used for forwarding (contains a colon, etc.).
- ssh inherits the app's environment (including the `SSH_AUTH_SOCK` launchd provides). An app started from Finder has a short PATH, so `/opt/homebrew/bin` and `/usr/local/bin` are appended, letting a `ProxyCommand` in ssh config find Homebrew tools.
- **Connection sharing (ControlMaster)**:
  - Regular commands add `ControlMaster=no`: they can reuse a master you already have open, but never start a new one. With `ControlPersist`, a background master would keep the app's pipes open and be outside the app's control.
  - The forward adds `ControlPath=none`: it always uses its own connection. On a shared master the forward would live in that master and survive turning the switch off or quitting the app.
- Each connection opens three SSH connections (install, forward, check). Install and check can reuse a master you already have open; the forward is always a new connection.
- Each host accepts at most 16 concurrent requests; extra connections are closed right away, so a runaway remote can't exhaust the app's file descriptors.
- Of those, at most 12 can be long-lived `saymend events` streams; the rest are kept for `say`, `dictate` and `status`. Every Claude Code session on the host that loads the mod may hold one events stream, so with many sessions open, reading aloud and dictation still get through. An events request over the limit gets the CLI contract's busy reply: `saymend: 同時開著的 saymend events 已達上限（12）` on stderr, plus an error object with `code` `busy` on stdout under `--json`, and exit 4.

## 7. History: the original Python bridge

Before this moved into the app, the Mac side was a Python script: `mods/saymend-voice/remote/saymend_remote.py` in claude-code-mods. The same file was also the remote client; running `saymend_remote.py connect <host>` in a Mac terminal was the bridge, and the window had to stay open.

Since the move, that file and its tests have been removed from claude-code-mods; they last exist in that repo at commit `fdeb73d`, and the mod's README now points to this document. The wire format, whitelist and install steps are defined by this repo (sections 3, 4 and 6); there's no need to consult the old file.

These were kept deliberately compatible, so hosts set up with the old script need nothing special:

- The client's location, file name and two symlinks are unchanged, and so is the wire format. On a host the old script set up, the app overwrites the install in place when it connects.
- The behaviour of `saymend` / `say`, and the exit codes and JSON shapes when the Mac is unreachable, are unchanged.

What people who used the old script will notice:

- The Mac side no longer needs python3 or a terminal window.
- One local socket per host (the old script shared one across hosts), which is what lets remote dictations be labelled with the host.
- Every ssh call adds `BatchMode=yes`, `ConnectTimeout=15` and `ControlMaster=no`, with `--` before the destination; the forward also adds `ControlPath=none`.
- Authentication failures and unconfirmed host keys are no longer retried forever.
- Whitelisted numbers must be ASCII (the old script's `\d` also accepted digits from other scripts).
- The unreachable message is now "連不上 Mac：Saymend 的遠端連線沒有開著，或 SSH 連線中斷" (instead of "…saymend-remote 沒有在執行…"). It still starts with `連不上 Mac`, and the exit codes and JSON shapes are unchanged.
- The client file keeps only the client; the `connect` / `uninstall` subcommands are gone (that's the settings tab now).
- At most 16 concurrent requests per bridge socket.

## 8. Verification record

### On the real machine (2026-11-28, Eugene)

With the app rebuilt after #95 and #96 were merged, all six passed:

- Picking a host from `~/.ssh/config` in the settings tab (the real config file).
- Connecting to an Ubuntu host.
- Running `/saymend status` on the remote host.
- Remote-triggered dictation: the HUD showed the source host, and the text came back to the remote host.
- Text read aloud through the Mac's speaker.
- Turning the switch off during a dictation closed the microphone immediately.

Later, the three settings-tab buttons were tried against the same Ubuntu host, and each responded correctly:

- **Test**.
- **Connect when the app starts**.
- **Remove the remote client**.

### Automated tests (2026-11-28, `feat/remote-bridge`, PR #96)

- `swift test` all green (SaymendCore 1065, SaymendControl 55, SaymendApp 170, including harnesses skipped by default). New tests:
  - `RemoteBridgeProtocolTests`: whitelist, request parsing, frame shapes, log summaries, host arguments, ssh config parsing.
  - `RemoteBridgeServerTests`: a real bridge socket + real `ControlServer` / `ControlService`, with a fake microphone and recognizer for CLI dictation. Covers:
    - status and version output.
    - HUD and History labels for remote dictation.
    - Cancel and microphone close on client disconnect and when the bridge is stopped.
    - No control connection is made for rejected requests.
    - Remote `--presence` is counted.
    - `say` gets the text on stdin and the voice as an argument, and is stopped on disconnect.
    - Logs contain no content.
    - Socket 0600, directory 0700.
  - `RemoteClientEndToEndTests`: the real Python client (through `bin/saymend` / `bin/say` symlinks) ⇄ the bridge. Covers output and exit codes, killing the client cancels the dictation, whitelist rejection exits 2, `say`, and the exit 3 / `not_running` / `unreachable` reporting when unreachable.
  - `RemoteLinkTests`: a fake ssh (`Tests/SaymendCoreTests/Fixtures/Remote/fake_ssh.py`) simulates the "remote" in a fake home directory on this Mac and really forwards a unix socket for `-N -R`. Covers:
    - The whole install → forward → check path.
    - BatchMode and `--` on every ssh call.
    - Turning the switch off removes ssh and the sockets, and cancels an in-flight remote dictation and closes the microphone.
    - Reconnecting after ssh is killed, including removing the leftover remote socket.
    - No retry on authentication failure; 2/4/8-second backoff on transient errors.
    - Stopping when python3 is missing on the host.
    - The Test button cleans up its temporary forward; removing the remote client.
    - `-p` / `-l` for manual hosts.
  - `RemoteBridgeManagerTests`: list persistence and de-duplication, the message when the control interface is down, cleanup of orphaned ssh after a crash (left alone when the start time doesn't match), `ssh -G` subtitles.
- Fixes added after code review: the connection-sharing handling above, the 16-request cap, the Test button's temporary forward being stopped on quit and recorded in a pid file, socket writes no longer holding the state lock (so turning a switch off can't stall the main thread when the peer stops reading), and no SIGPIPE from pipe writes. Each has a test that fails when the fix is removed (4 mutations).
- All 11 mutations were caught: 9 by assertions directly. "Test button leaves the forward running" makes the production code hang, so the test fails by timeout. "Orphan cleanup ignores the start time" was missed at first because the assertion ran too early; adding a wait fixed that.
- Settings UI: rendered to PNG with `RemoteSettingsSnapshot` (skipped by default; `SAYMEND_SNAPSHOT_DIR=<dir>`) to check the layout.

### Reading aloud now uses Settings › 朗讀 (Read aloud) (2026-12-01 to 12-02, PR #105)

The bridge's `say` now goes through the app's speech service, and the remote client also understands `saymend say`.

- On the real machine (Eugene, 2026-12-02): Claude Code on the remote host, with saymend-voice 0.8.1 and no `speaker`, had replies read aloud on this Mac through the remote client's `saymend say`. The local checks (試聽 / Preview for all three providers, falling back to the system voice when the cloud provider fails) are in section 6 of [control-interface.md](control-interface.md).
- Automated tests:
  - `RemoteBridgeServerTests`: `say` goes through the speech service; a cloud failure adds an err frame `say: <reason>，改用系統語音` and still exits 0; when even the system voice fails, it exits 1 with the reason; a client disconnect cancels the speech.
  - `RemoteClientEndToEndTests`: the real Python client runs `saymend say -v …`; the text and voice reach the Mac just like with `say`, and it exits 3 when the Mac can't be reached.
  - Mutations: "client disconnect doesn't cancel the speech" and "the client doesn't map `saymend say`" were both caught.

### Events stream limit (2026-12-02)

Why: on 2026-12-02 from 18:35 to 21:55, more than 40 Claude Code sessions were open at once on `woow-k3s-2` (started by omnigent in tmux). Each loaded saymend-voice and held a `saymend events` stream, filling all 16 slots; the rest retried every 60 seconds, and the Mac logged about 4,900 "同時進行的請求已達上限（16）" rejections. During that time the host's `say` and `dictate` were rejected too.

- Automated test: `RemoteBridgeServerTests/eventStreamsAreCappedSoOtherRequestsStillGetThrough`. With a limit of 4 and 2 for events: the third events stream gets busy (exit 4, the `--json` error object, stderr and the log line) while `status` still exits 0; after one events stream disconnects, a new one gets in.
- All 4 mutations were caught: no events limit check, not releasing the slot on disconnect, going back to exit 2 (the mod would take it for an old CLI), and no error object under `--json`.
- The mod also stops holding an events stream while voice mode is off (the matching claude-code-mods PR); the two changes together cut the number of connections at the source.


These situations only have automated tests and haven't been deliberately triggered on the real machine:

- Reconnecting after a network drop.
- The error shown for an authentication failure or an unconfirmed host key.
- Stopping ssh when the app quits.
- Cleaning up a leftover ssh on the next launch after a crash.
