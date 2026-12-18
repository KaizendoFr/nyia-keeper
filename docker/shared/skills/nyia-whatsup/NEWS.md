# Nyia Keeper news

What is new for you, newest release first. 3 to 6 lines per release. Full list: `CHANGELOG.md` of the project.

## 0.1.0-beta.27

- **`/nyia-whatsup nyia`**: what is new in Nyia itself, in a few lines. `/nyia-whatsup` alone stays your team's news.

## 0.1.0-beta.26

- **Web UI, one fixed address per project**: pair a browser once, it stays paired for 30 days. Start `nyia-claude --web --command-mode full`, then open the same address or your bookmark.
- **`nyia web`**: lists the running web UIs and their address.
- **The pairing link stays visible**: the launch waits for Enter before claude takes the screen.
- **Updates**: from the next update on, accepting one at launch stops and asks you to run the command again. The old version no longer starts once more.

## 0.1.0-beta.25

- **Chief of staff role**: `--role chief-of-staff` keeps your tasks, ideas and limits in three Markdown files. Start with `/nyia-cos-setup`.
- **Web UI in a workspace**: `nyia-claude --web --command-mode full` also works in a workspace launch.
- **Default flavor and role**: set `flavor=python` in your project config, and a plain `nyia-claude` starts the python image. A team can set both in its shared config. How: `docs/CONFIGURATION.md`.
- **Numbered tables**: every table starts with a number per line (`A0`, `A1`), so you can answer `A1: yes`.
