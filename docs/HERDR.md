# Use Nyia Keeper in Herdr

[Herdr](https://herdr.dev) is a terminal multiplexer for AI agents: one window, one pane per agent, and the state of each agent at a glance. Nyia Keeper works inside it. Herdr is a separate project: this page covers only the Nyia side, and links to Herdr's own documentation for the rest.

## Quick start

1. Install Herdr and learn its keys from its own site: [herdr.dev](https://herdr.dev). Nyia does not install or update it.
2. Open a Herdr pane in your project directory.
3. Start your assistant as usual: `nyia-claude`, `nyia-codex`, `nyia-opencode` or `nyia-opencodev2`. Options such as `--reviewer`, `--web` and `--login` work the same.

The pane then shows the agent's name and its state (idle, working, blocked).

## What works today

Start `nyia-claude`, `nyia-codex`, `nyia-opencode` or `nyia-opencodev2` in a Herdr pane. The pane shows the name of the agent.

Without help, Herdr would show `unknown`. It looks at the process in the pane, and that process is `docker`. So Nyia starts the docker client with `HERDR_AGENT=<name>` in its environment. Nothing else changes.

- It is on by itself. There is no setting and no flag.
- It needs Herdr's own variables: `HERDR_ENV=1` and a pane id like `w1:p1`. Without them, a launch is exactly the same as before.
- Herdr is installed and updated by you, outside Nyia, and Nyia never runs it.
- Vibe has no name in Herdr, so its pane stays `unknown`.

Measured with Herdr 0.9.5.

## The live state

Once the pane is named, Herdr shows the state by itself: it reads the screen and the title of the pane. Measured with Herdr 0.9.5, for claude and codex: idle at the prompt, working during a turn, blocked at a permission prompt, idle again after. Without the name, Herdr shows the pane as unknown. Not measured: opencode and opencodev2. Vibe has no name in Herdr, so its pane stays unknown.

## Nothing of Herdr enters the container

The name is set only in the environment of the docker client on your computer. No `HERDR_*` variable, no socket and no path goes into the container. Nyia does not call `herdr` at all.

## Without Herdr

Nyia works the same. If Herdr is missing, old or odd, Nyia does not fail and does not wait.
