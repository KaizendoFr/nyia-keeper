# Use Nyia Keeper in Herdr

[Herdr](https://herdr.dev) shows your AI agents side by side, with the state of each one at a glance. Nyia Keeper works inside it. Herdr is a separate project: you install and update it yourself, and this page covers only the Nyia side.

There are two Herdr programs, and they learn the state of an agent in different ways:

| | Herdr app | Herdr in the terminal |
|---|---|---|
| What it is | a window of its own (`herdr-app`) | a terminal multiplexer (`herdr`) |
| How it knows the state | the agent reports it | it reads the screen of the pane |
| What Nyia does | nothing: the report crosses the container | gives the pane its agent name |

## Quick start

1. Install Herdr from its own site: [herdr.dev](https://herdr.dev).
2. Open a terminal in Herdr, in your project directory.
3. Start your assistant as usual: `nyia-claude`, `nyia-codex`, `nyia-opencode`, `nyia-opencodev2` or `nyia-vibe`. Options such as `--reviewer`, `--web` and `--login` work the same.

## Herdr app: add Nyia to the `+` menu

```bash
nyia herdr setup
```

It adds one entry for each `nyia-*` assistant installed on your computer, so you start "Nyia Claude" with a click. You run it once; no install, update or launch runs it for you. It needs `jq`.

- It shows the entries and asks before it writes.
- It writes to Herdr's own file for this, `~/.config/herdr-app/programs.json` (or the folder in `HERDR_APP_HOME`, or `XDG_CONFIG_HOME`).
- It only adds missing `nyia-*` entries. Your other entries stay, and so do your changes to a Nyia entry.
- It keeps the old file beside the new one, as `programs.json.nyia-<time>.bak`.
- When a rewrite could lose something (the file is a link, holds a number or the same key twice), it changes nothing and prints the entries for you to paste.

To renew an entry, delete it from the file and run the command again. To undo, delete the `nyia-*` entries or put the `.bak` file back.

Once the agent reports itself, the pane shows the agent's own name, for example "Claude Code": Herdr gives an agent's report priority over the menu entry.

The format was read in the source of Herdr app 0.1.21.

## Herdr app: the live state

An agent reports its state with an escape code (OSC 7501) that it prints in the terminal. It crosses the container unchanged, so Nyia does nothing for it and there is no setting.

- Measured with Claude Code in a Nyia session: waiting for an answer, then idle. Not measured: "working" during a turn.
- Codex, OpenCode and Vibe contain the same code; not measured.

## Herdr app: extensions that come with a project

The Herdr app offers to install the extensions ("mods") it finds in `.herdr/mods/` of a repository. **An accepted mod runs on your computer, with your rights, outside the container.** An assistant must not be able to write one, so `.herdr/` is read-only in a session: when the Herdr app is installed on your computer, or when the project already has that folder.

- Nyia creates an empty `.herdr/` in the repository when it is missing. Git does not show it.
- A `.herdr/` that your team committed stays readable in the session.
- Write project mods on your computer, not in a session. In a session, a git command that changes files in `.herdr/` fails.
- The launch stops when `.herdr` or `.herdr/mods` is a link or a file, or when something below `.herdr/mods` is a link or has a second hard link. The message names the path.
- A repository inside another folder that the session can write is less protected: the session can replace the whole repository. Keep workspace members outside the root folder.
- **Refuse a mod that you or your team did not write.** Nyia does not judge what is already in the folder, and some cases are not covered: see [the threat model](THREAT_MODEL.md#the-edges-know-these).

## Herdr in the terminal: name and state

Without help, Herdr would show `unknown`. It looks at the process in the pane, and that process is `docker`. So Nyia starts the docker client with `HERDR_AGENT=<name>` in its environment. Nothing else changes.

- It is on by itself. There is no setting and no flag.
- It needs Herdr's own variables: `HERDR_ENV=1` and a pane id like `w1:p1`. Without them, a launch is exactly the same as before.
- Once the pane is named, Herdr reads the state from the screen and the title. Measured with Herdr 0.9.5, for claude and codex: idle at the prompt, working during a turn, blocked at a permission prompt, idle again after. Not measured: opencode and opencodev2.
- Vibe has no name in Herdr, so its pane stays `unknown`.

## Nothing of Herdr enters the container

No `HERDR_*` variable, no socket and no path of Herdr's own files goes into the container. Nyia never runs `herdr`.

## Without Herdr

Nyia works the same. If Herdr is missing, old or odd, a launch does not fail and does not wait.
