# Web UI: `nyia-claude --web` and `nyia-opencodev2 --web`

`--web` starts [T3 Code](https://github.com/pingdotgg/t3code) (a third-party web UI, MIT licence) inside the
normal assistant container, beside the terminal session. You use it in a browser **on the same computer**.

| Assistant | `--web` |
|---|---|
| claude (`nyia-claude`) | works |
| OpenCode V2 (`nyia-opencodev2`) | works (see "OpenCode V2" below) |
| codex, vibe, OpenCode V1 | not supported |

OpenCode V2 (`nyia-opencodev2`) is in the Nyia Keeper dev checkout only: an installed release does not have this command yet.

## Start

1. Sign in once with a plain launch: `nyia-claude`, sign in at the terminal, then exit.
2. Start the web launch: `nyia-claude --web --command-mode full`
3. The terminal prints the line `Pairing URL: http://127.0.0.1:<port>/pair#token=...`. Open that address once in your
   browser: it ties that browser to this session. The project is already added in the UI.
   The launch then waits for Enter, because the assistant's terminal screen takes the whole window and would
   hide that line. The link works once, for 5 minutes; after 5 minutes the assistant starts by itself.
4. The claude terminal session runs in the same terminal. When it ends, the container stops and T3 with it.

**Next time, no link is needed.** Each project has its own fixed address, `http://127.0.0.1:<port>`, and the browser
you paired stays paired for 30 days. Start the web launch, press Enter, then open that address (or your bookmark).
`nyia web` on the host lists the running web UIs with their address; `/nyia-to-web` in the terminal session shows it too.
When the address is already in use, the launch says so and uses another one: pair again with the link it prints.

## What you need to know

| # | Topic | Fact |
|---|---|---|
| 1 | Who can reach it | Only this computer (`127.0.0.1`). A browser that is not paired gets T3's empty start page and no data. |
| 2 | What the UI can do | T3 has its own terminal: the same power as claude's Bash tool. The container is still the boundary. |
| 3 | Command mode | `--command-mode full` is required: the pinned T3 release has no switch to turn its terminal off. |
| 4 | Network mode | The default network mode only. `restrict-local` is refused in this version. |
| 5 | Other flags | `--agent` and `--rag` are refused with `--web`. |
| 6 | Image | Needs a current claude image (rebuild or pull if the launch says the image is too old). |
| 7 | Download | T3 is downloaded once from GitHub (172 MB), checked against a pinned sha256 before it is unpacked. |
| 8 | Where it is stored | `~/.config/nyiakeeper/t3/<version>/` (the program) and `~/.config/nyiakeeper/web/<project>/state/` (its state). |
| 9 | How to delete it | Close every `--web` launch, then delete those two folders. The next launch downloads it again. |
| 10 | Telemetry, updates | Turned off by a policy file that Nyia writes for each launch. T3 never updates itself. |
| 11 | Workspaces | Work for both assistants. T3 shows one project, the workspace root; the assistant reaches the other repositories by path (`/workspace-repos/...`), like in the terminal. A read-only repository stays read-only. |

## Voice

T3 can transcribe your voice with a local model: in T3's settings, open the transcription models and download one
(a Parakeet model from the recommended list works). No subscription is needed. The model is stored in T3's state
folder, so each project downloads its own copy.
T3's own guide: [Voice input](https://github.com/pingdotgg/t3code/blob/main/docs/user/voice-input.md) (it describes T3's
latest version; Nyia pins 0.1.16, so a detail may differ).

## Going from the terminal to the web UI

The terminal chat does not appear in the web UI. To continue there, type `/nyia-to-web <what you want to do>` in the
terminal: it saves the session state and opens a new chat in the web UI with a short handover. By hand: run
`/nyia-checkpoint`, then open a new chat in the project that is already listed. It reads the same files and gets the same Nyia rules.
The other way works directly: a web chat is listed by `claude --resume` in a plain launch.

## Known limits

- The model is chosen in T3's model picker (its own default at first), not by Nyia's launch settings.
- T3 sends the first message of each chat to a small claude model to write the chat's title.
- The terminal session and the web UI are two separate claude sessions on the same files. Both can run at the
  same time, but nothing coordinates their edits: do not let both change the same files at once.
- Browsers do not separate cookies by port: after pairing, any other web server on `127.0.0.1` that this browser
  visits receives T3's session cookie. If you run local web servers you do not trust, use a separate browser
  profile for the web UI.
- **Start the web launch first, then open the bookmark.** While a project's web UI is stopped, another program on this
  computer (a process in another Nyia container too) could listen on its fixed address and receive the cookie of your
  paired browser, then use it on that project's web UI later. To cancel every pairing of a project: close its web
  launches and delete its state folder (line 9 above; this also deletes T3's own chat list for the project).
- A lost pairing URL cannot be made again: end the launch and start it again.
- The pairing data sits in T3's state folder, which processes in the container can read (same box, same user).
- Your chats are claude's own sessions: a web chat can be resumed later with `claude --resume` in a plain launch.
- Claude terms: T3 drives the unmodified `claude` program with your own sign-in; Nyia and T3 never handle your token.
  This is not an Anthropic product and nothing here is endorsed by Anthropic.
- Other assistants: codex, vibe and OpenCode V1 are not supported.

## OpenCode V2 (`nyia-opencodev2 --web`)

Start it the same way: `nyia-opencodev2 --web --command-mode full` (sign in or set a provider with a plain
`nyia-opencodev2` launch first). The image must be a current opencodev2 image (rebuild or pull if the launch
says it is too old). What differs from claude:

- T3 starts its own private `opencode serve` on a loopback port. It never installs, upgrades or signs in.
- The Nyia prompt and the "no hosted models" setting reach that server through T3's policy file, for each
  launch. The built-in hosted `opencode` provider (free hosted models) is off and OpenCode auto-update is off.
- OpenCode is always on in T3: at each launch Nyia enables it in the project's T3 settings file
  (`userdata/settings.json`) when it is off, says so in one line, and keeps every other setting.
- A web chat has the Nyia prompt, the provider block and, in a workspace, access to its repositories only: the mesh and RAG servers of a plain launch are not in it
  (`--rag`, `--agent` and `--reviewer` are refused with `--web`).
- A web chat is a normal OpenCode session. A plain launch and the web UI run two OpenCode servers over one
  session store.

Measured limits of OpenCode V2 in the web UI:

- T3's private opencode server answers its web page without a password on a loopback port (its API needs the
  password). Any process on this computer can read that page.
- The model catalog name `models.opencode.ai` is asked (by OpenCode, as in a plain launch).
- The first message of a chat is sent to the model to write the title.
- A model provider that your own project config defines behaves as in a plain `nyia-opencodev2` launch: Nyia
  turns off only the built-in hosted provider, and does not ask for approval of providers your project defines.
- Network: host networking restricts nothing outbound. The check made on the VM is a measurement of sampled
  flows (start, pairing, project add, one browser chat turn, one CLI thread), not a guarantee. It showed no
  destination beyond what a plain launch also contacts; the offline run and the normal-network run are reported separately.
