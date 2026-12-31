# Output style and accessibility

Nyia tells every assistant to answer in a fixed, short, explicit style. It was written for readers
who lose the thread in long answers (ADHD, dyslexia, tired or hurried people).

## What you get

- The answer comes first, in 1-2 sentences.
- Sentences have 25 words at most, and paragraphs 3 sentences at most.
- Facts are restated, never replaced by "as above". Acronyms are defined at first use.
- There is no filler, no flattery and no narration.
- Task answers, summaries and idea discussions use one block:

```
Status: fixed, 12 of 12 tests pass.
What: the login crash is gone (`src/auth.js:45`).
Why: the API returns null for deleted users.
Next: deploy `src/auth.js`.
```

- A one-line fact is only the answer. A question to you comes with why it matters.
- Ambiguous requests get an answer plus a line such as `Assumption: you mean the staging server.`
- After a short answer you may see `Go deeper on: the cache, the retry logic?`
- A deep dive ends with `Back to the main task:` and 3 bullets at most: goal, status, next.

Labels are written in the language of the answer.

## Tables

Every table starts with a `#` column: `A0`, `A1` for the first table of an answer, `B0`, `B1` for the next. You can
then answer line by line: `A1: yes, B0: later`. Letters start again at `A` in every answer; only an item that stays open
over several answers keeps its own number (`T1`, `T2`). After it, recurring data always uses the same headers, with one line
of context above the table.

| Data | Headers |
|---|---|
| Plans or work | `Item / State / Next` |
| Findings | `Severity / File:line / Problem / Fix` |
| Options | `Option / Gain / Cost / Risk` |
| Test results | `Suite / Pass / Fail / Note` |

## Launcher output level

This page is about the assistant's chat replies. How much the Nyia **launcher** prints on your terminal is a
separate key, `log_level` (`critical`, `warning` or `debug`; `--verbose` means `debug`). See
[Configuration](CONFIGURATION.md#log-level-log_level).

## Emojis and humour

Unicode emojis are off by default. Turn them on with `output_emoji`:

```
nyia config global output_emoji=on      # every project
nyia config project output_emoji=off    # this project; wins over global
```

An invalid value gives a warning and `off`. Humour stays on: it is a short aside, marked with an ASCII emoticon such as `;)`.

## Language

Two settings choose the language. Both default to English.

```
nyia config global language=fr          # chat replies in French, every project
nyia config project docs_language=en    # this project's Nyia files stay English
```

| Setting | Governs | Default |
|---|---|---|
| `language` | Chat replies | `en` |
| `docs_language` | Nyia plans, `decisions.md`, `context.md`, checkpoint notes | follows `language` |
| (none) | Code, comments, identifiers, branch names, commit messages | always English |
| (none) | Field names, `Status:` values, template headings, `MUST-FIX` lines | always English |

If you write in another language, the reply follows your message. Nyia files keep `docs_language`.
The fixed English parts are read by Nyia's own tools, so they never change.

Values are codes from a closed list: `nyia config --help` prints it. An unknown value gives a warning and English.
A team pins `docs_language` in `.nyiakeeper/shared/config/nyia.conf`, which wins over each member's global setting.
For a tone or dialect the list does not have, write it in a prompt override file.

## When the style does not apply

| Case | What happens |
|---|---|
| Files, commits, code, tool input | The style never applies |
| Exact format required (JSON, a template, a parser contract) | The format wins |
| A skill, persona or team template | Its own format wins for that output |
| You ask in the chat ("long version", "reply in JSON") | Your request wins for that answer |
| Automated review prompts | They use their own fixed prompts, without this style |

Prompt override files cannot remove the style. It is Nyia's base behaviour, not a security rule.

## Use the same rules in another AI tool

[Download the rules as a plain-text file](talk-to-me-rules.txt) and paste them into one of these places. The file
holds this style without the parts that need Nyia Keeper, and two more rules: inference labels and "Coming back".
It is a style we use, not a tested treatment.

| Tool | Where | Source |
|---|---|---|
| Claude Code, always on | Save as a custom output style: `~/.claude/output-styles/talk-to-me.md` (user) or `.claude/output-styles/talk-to-me.md` (project), with frontmatter `name`, `description`, `keep-coding-instructions: true`. Then run `/output-style talk-to-me` or pick it in `/config`. Restart Claude Code after creating the file. | https://code.claude.com/docs/en/output-styles |
| Claude Code, per project | Paste into `CLAUDE.md` (project) or `~/.claude/CLAUDE.md` (user). | https://code.claude.com/docs/en/memory |
| Claude.ai | Settings, then "Your Claude" (older layout: "Account"), field "Instructions" (profile preferences, applies to all chats). | https://support.claude.com/en/articles/10185728-understanding-claude-s-personalization-features |
| ChatGPT | Web and desktop: Settings, Personalization, "Custom Instructions" box. Mobile: Settings, Customize ChatGPT. | https://help.openai.com/en/articles/8096356-custom-instructions-for-chatgpt |
| Codex CLI | Paste into `~/.codex/AGENTS.md` (global) or `AGENTS.md` in the repo root (project). Closer files override earlier ones. Default limit: 32 KiB combined. | https://developers.openai.com/codex/guides/agents-md (redirects to learn.chatgpt.com/docs/agent-configuration/agents-md) |


Tip: if the full text feels too long, start with the "Rules" section alone.

The text of that file is licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/): copy, adapt and
share it, also commercially, with credit to Nyia Keeper. The rest of Nyia Keeper keeps its own licence.

## Limits

- The rules guide a model. They do not guarantee every answer.
