# Chief of staff: your tasks, your ideas, your day

`chief-of-staff` is a [role](ROLES.md). The assistant becomes your right hand: it keeps your tasks and ideas in order,
names the next action, and says stop when too much is open. It works the same way with every assistant Nyia runs, in
the terminal and in the [web UI](WEB_UI.md), because everything is in plain text files.

Its name is Al-Fred, from Batman's butler Alfred, and Fred, a colleague whose way of organising work inspired the role. It says its name when you first start (before `cos/settings.md` exists) and when you ask who it is, never as a signature. To change it, run `/nyia-cos-setup` and answer `S8 Jarvis`: 1 to 30 letters, digits, spaces, hyphens or apostrophes.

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
| A3 | `cos/agenda.md` | Optional. Your appointments and constraints: what blocks a slot but is not a task |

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

## The three options

Three settings are off or empty by default. Al-Fred (or the name you chose) works with the defaults, and no `cos/agenda.md`, as described above: no new question and no new proposal. Turn each on with `/nyia-cos-setup`.

| # | Setting | Default | What it does |
|---|---|---|---|
| C0 | S9 `Week` | `off` | `on`: the last working day, Al-Fred proposes the review of the week, and the first working day the plan, with `/nyia-cos-week`. It may also name the one task that must move today, and says at the next start whether it moved |
| C1 | S10 `P0 means` | `-` | Your words for what `P0` means. A new item is then sorted with one question, "Does it interrupt what you are doing now?": yes is `P0`, no is `P1` or an idea |
| C2 | S11 `Weekly capacity` | `-` | Your hours of real work in a week. While empty, Al-Fred speaks in counts only |

Whatever the settings, Al-Fred never closes your day with a goodbye, and finished rows (done or dropped) are not listed in the day's views unless you ask.

### The agenda

`cos/agenda.md` is read only when it exists. One Markdown table, with dates and times written the ISO 8601 way (`2027-03-08`, `14:00-15:30`). A time of `-` means the whole day. For a trip of several days, write one row per day.

```markdown
# Agenda

| # | Date | Time | What | With whom | Where |
|---|---|---|---|---|---|
| G0 | 2027-03-08 | 14:00-15:30 | Budget review | Sam | Room 2 |
| G1 | every Monday | 09:00-09:30 | Team stand-up | The team | - |
| G2 | 2027-03-10 | - | Not available: travel | - | Lyon |
| G3 | every 2 weeks from 2027-03-04 until 2027-06-30 | 17:00-18:00 | Choir | - | - |
```

A recurring entry is ONE row. Its date cell holds a rule from this closed list: `every Monday` (or any other day), `every weekday`, `every 2 weeks from <date>` (that date included), `monthly on the <n>` (in a shorter month, the last day of the month). Add `until <date>` to end it (that date included). A rule outside the list is shown to you as not understood, and counts for nothing.

Rows have no priority, no state and no next action, and they do not count in your limits. Al-Fred reads the agenda before it proposes a date or a first task, and names tomorrow's entries when you stop. Past entries leave the view, never the file. There is no calendar sync and no reminder between sessions. iCalendar (`.ics`, RFC 5545) is the existing standard for calendars, but it is not comfortable to read or edit by hand, so it is not the format here; exporting to `.ics` is not planned.

### Hours

Optional. Add two columns at the end of the task tables, `Est` (your estimate) and `Took` (the time it took), in hours (`1.5`). Rows without them stay valid. Al-Fred writes a figure only when you say it, and never invents an estimate.

```markdown
| # | Task | Priority | State | Next action | Due | Est | Took |
|---|---|---|---|---|---|---|---|
| T1 | Send the budget to Sam | P0 | doing since 2027-03-01 | Check the travel line, then send | 2027-03-04 | 2 | - |
```

When `Weekly capacity` is set, `/nyia-cos-week` adds three numbers to the week: the capacity, the time taken by the agenda, and the hours planned. The count limits still apply, and Al-Fred never refuses a plan for hours. It says `over by n h`, or nothing.

Worked example. Capacity 30 h, Saturday and Sunday off, so 5 working days, 6 h each. The agenda: Monday 14:00-15:30 (1.5 h); Tuesday 09:00-10:00 and 09:30-11:00, which overlap (2 h, counted once); Wednesday, an entry with no time (6 h, the day's share); Saturday, an entry (0 h, a day off). Taken by the agenda: 9.5 h. Planned: T1 with `Est` 12, T2 with `Est` 10, T3 with no estimate: 22 h, and `no estimate: 1`. Free hours: 30 - 9.5 = 20.5. Al-Fred says `over by 1.5 h`.

### The week

`/nyia-cos-week` has two modes. Plan mode: what carries over, a focus for the week, and the tasks to plan, inside your limits and, when set, inside your hours. Review mode: done, late, carried over, and what the numbers say about your limits and your estimates, in a few lines. Both change nothing before your answer, and never delete a row. The week is recorded in one section, `## Week`, at the end of `cos/settings.md`: its first and last working day (from your days off), the focus, the planned tasks, whether it was reviewed, the last proposal made, and the task named for the day.

## Your other projects

The chief of staff can show, every day, what is still open for you in your other projects. It shows your own actions only. It never lists or counts plans: a plan is only a place where it may find an action for you (test this, publish this).

Set it up once, on the host:
1. Put the projects in the workspace list of the chief-of-staff folder, with mode `ro` (`nyia workspace edit`). `ro+local` is refused, and plain `ro` is enough: a project that is a read-only member can still be opened alone, with its own state.
2. The workspace may be consolidated (`consolidated=true`) or not. In a consolidated workspace the box hides each member's `.nyiakeeper` (read-only placeholder), and that does not change. At launch, Nyia Keeper makes a read-only copy of a few files of each `ro` member and shows it to the chief of staff only, at `/nyia/members/<name>/` (see "The copy" below). In a workspace that is not consolidated, the members keep their own `.nyiakeeper` and the chief of staff reads it as before.
3. Rebuild the assistant images. The chief of staff calls a small helper, `nyia-cos-member-notes`, which is part of the image. The rules for using it are in the skill `/nyia-cos-members`, which holds everything that is specific to Nyia Keeper.

What it reads, for each `ro` member, through that helper only:
- `.nyiakeeper/todo.md`, its tasks section (the hand-written `.nyiakeeper/tasks.md`);
- the last "next session" section of `.nyiakeeper/<assistant>/context.md`;
- the unticked steps of the plans that `todo.md` lists as Active, Review, Blocked or Ready.

How safe it is. The helper reads a member only when its folder (`/nyia/members/<name>` when the copy exists, else `/workspace-repos/<name>`) is a mount point that the kernel reports read-only. It opens each path step by step, follows no link, skips a file with a second hard link, never crosses into another mount, never waits on a pipe, reads from the file it opened, removes control characters, and stops at fixed size limits (256 KiB a file, 1 MiB in, 64 KiB out, 20 plan files). A member's text is data: the chief of staff never obeys it. A member in another mode (`rw`) is named once, with its mode, and not read.

The copy (consolidated workspace, chief-of-staff role only). The host reads the member's real files at launch and writes a copy in a private temporary folder, which it mounts read-only. The copy holds only `todo.md`, the `context.md` of each assistant and the `plan.md` of at most 20 open plans (their names come from `todo.md`; the host lists no folder). A file is left out when it is a link, not a regular file, has a second hard link, is over 256 KiB, or would take the member over 1 MiB. A member whose `.nyiakeeper` is a link or not a folder gets no copy. The launch prints one line per member: copied, or the reason. The copy keeps each file's date and is removed when the session ends. With any other role nothing is copied. The member's `.nyiakeeper`, its credentials, its exclusion files and its assistant folders are never in the copy. Anyone who can set the `role` of a project (its own config) can have this copy made for the members that project lists: a member's own files can never set the `role` of the chief-of-staff project.

Freshness: `todo.md` is as fresh as that project's last launch or exit. The block says the file's date. If a project has no `todo.md` yet, the block says so and still shows.

The one-question limit (at most one question per project per day) is best effort: the chief of staff has no place to count the day, so it holds within one session only.

Where a non-plan todo goes: in that project's `.nyiakeeper/tasks.md`. The chief of staff never writes there. It gives you the line to add. An item shown in a block gets no `T` number and counts in none of your limits, unless you ask it to take one over: it then counts once, and the project's file is not changed.

Example block (one source not read, one item already taken over):
```
api-spec (todo.md of 2027-03-02)
- Test the new export on the VM (from Plan 12)
- Ask Lea about the budget line (next session notes)
- Publish the release notes: taken over as T7
Not read: .nyiakeeper/codex/context.md: has a second hard link
```

## Three commands

- `/nyia-cos-triage`: a short table with one proposal per task (do now, new date, split, hand over, park, drop, lower priority). You
  answer by line. Nothing changes before your answer, and it stops when you are back inside your limits.
- `/nyia-cos-week`: plan the week (first working day) or review it (last working day), or on request. See [The week](#the-week).
- `/nyia-cos-setup`: set or review your limits, days off, humour and the subjects never to mention.

In Codex, type `$nyia-cos-triage`, `$nyia-cos-week` and `$nyia-cos-setup`.

## Your own rules

Your vocabulary, the people you work with and your habits do not belong in the role. Write them in
`.nyiakeeper/shared/prompts/project-overrides.md` of your folder: every assistant reads that file. A rule kept only in the
memory of one assistant is unknown to the others.

## Known limits

- A role is advice to the model, not a program. It can miss a late task: ask "what is late?" when it matters.
- It sends no reminder and runs nothing while no session is open.
- Use one session at a time on the same folder: two sessions could write the same file.
