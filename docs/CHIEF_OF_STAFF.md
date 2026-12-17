# Chief of staff: your tasks, your ideas, your day

`chief-of-staff` is a [role](ROLES.md). The assistant becomes your right hand: it keeps your tasks and ideas in order,
names the next action, and says stop when too much is open. It works the same way with every assistant Nyia runs, in
the terminal and in the [web UI](WEB_UI.md), because everything is in three plain text files.

## Start

1. Make a folder for it (a git repository, like every Nyia project), and go there.
2. Choose the role: `nyia config project role=chief-of-staff`
3. Launch your assistant, for example `nyia-claude`.
4. Say what is on your mind. The first time, the assistant shows one table of settings and asks for your values.
   Answer by line (`S0 5, rest ok`), or `ok` to take the proposed ones.

To try it once, without changing the config: `nyia-claude --role chief-of-staff`

## The files

| # | File | Content |
|---|---|---|
| A0 | `cos/tasks.md` | Your tasks, with a priority, a state, a next action and a due date |
| A1 | `cos/ideas.md` | Your ideas. An idea becomes a task only when you say so |
| A2 | `cos/settings.md` | Your limits and preferences |

To export them, copy the folder `cos/`, or commit it. If others can read the repository, they can read your tasks.

Example of `cos/tasks.md`:

```markdown
# Tasks

| # | Task | Priority | State | Next action | Due |
|---|---|---|---|---|---|
| T1 | Send the budget to Sam | P0 | doing since 2027-03-01 | Check the travel line, then send | 2027-03-04 |
| T2 | Choose the new meeting tool | P1 | waiting: Lea since 2027-02-26 | Ask Lea for her two favourites | 2027-03-10 |
| T3 | Write the page that lists who does what | P2 | todo | List the five teams | - |
```

Example of `cos/ideas.md`:

```markdown
# Ideas

| # | Idea | Why | State | Added |
|---|---|---|---|---|
| I1 | One page that lists who does what | New people ask every time | task T3 | 2027-03-02 |
| I2 | Change the logo | Looks old | parked | 2027-02-27 |
```

A number is for life: `T2` is always the same task, in every session, even after a stay among the ideas.

## The frame

The limits are yours. The proposed ones are 3 tasks in progress, 2 urgent ones (`P0`), 15 open, and 7 days without news.

| # | When | What the assistant does |
|---|---|---|
| B0 | A new task passes a limit | It gives the numbers and asks what leaves first, with one proposal |
| B1 | A task is late or silent for too long | It names that task at the start of the session, with its next action |
| B2 | 3 tasks are late, or 2 limits are passed | It proposes `/nyia-cos-triage` before new work |
| B3 | You passed a limit 3 times in 14 days | It proposes to review your settings: the limit may be wrong |

You always decide. Until you answer, a task over the limit waits among the ideas, so nothing is lost. If
you say yes, it goes in, and the alert does not come back that day.

## Two commands

- `/nyia-cos-triage`: a short table with one proposal per task (do now, new date, split, hand over, park, drop, lower priority). You
  answer by line. Nothing changes before your answer, and it stops when you are back inside your limits.
- `/nyia-cos-setup`: set or review your limits, days off, humour and the subjects never to mention.

In Codex, type `$nyia-cos-triage` and `$nyia-cos-setup`.

## Your own rules

Your vocabulary, the people you work with and your habits do not belong in the role. Write them in
`.nyiakeeper/prompts/project-overrides.md` of your folder: every assistant reads that file. A rule kept only in the
memory of one assistant is unknown to the others.

## Known limits

- A role is advice to the model, not a program. It can miss a late task: ask "what is late?" when it matters.
- It sends no reminder and runs nothing while no session is open.
- Use one session at a time on the same folder: two sessions could write the same file.
