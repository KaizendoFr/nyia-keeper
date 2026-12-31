# Nyia Keeper news

What is new for you, newest release first. 3 to 6 lines per release. Full list: `CHANGELOG.md` of the project.

## 0.1.0-beta.31

- **Stronger containers**: a session can no longer gain root's powers inside its container, and it may run at most 4096 processes and threads. A very large parallel build that reaches the limit needs fewer jobs.
- **Codex has a system call filter again**: as a reviewer, a screen or a normal session. There is nothing to set.
- **`restrict-local` needs new images** (firewall version 3), because their start script changed: `nyia update` brings them. If you build your own, build them again with `--egress`.

## 0.1.0-beta.30

- **Security fix, please update**: a cloned or shared project could run a file of its own on your computer when you launched Nyia in it. It no longer can. The same is fixed in `nyia mesh verify`.
- **Your personal overlay asks too**: `--build-custom-image` shows `~/.config/nyiakeeper/<assistant>/overlay/Dockerfile` when it is new or changed, and asks before it builds. `--status` shows both overlays and their approval.
- **`nyia rollback` is safe again**: up to beta.27 it deleted the other programs in `~/.local/bin`. Update first, never roll back from beta.27 or older.
- **More questions at launch, once**: Nyia asks when a project protection (`restrict-local`, `command_mode=safe`) disappears, and shows more git settings of a project that can run a program. With no terminal, a launch that needs your answer stops and says why. A broken global config stops the launch too, and `team_dir` must be an absolute path.
- **Hidden files stay hidden in a git worktree**: a worktree made in a session holds placeholders, and a commit there keeps the real content. If you use git-crypt, its key in `.git` is hidden too: lock and unlock on your computer, not in a session.
- **`--rag` keeps its index outside the project**: the first launch with `--rag` builds it again. An index that came with a project is ignored.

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
