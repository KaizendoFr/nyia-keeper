# Audit log

Nyia Keeper keeps a sealed log of what it observed on your computer about each launch, and a second, separate one for
what an outside program reports. It detects accidental damage and
edits by someone who cannot recompute the seal. It does not stop someone who can write its volume (see "What
`verify` proves", below). It is on by default. It is not a compliance product: norms certify
organisations, not tools.

## What it is

- One container per computer, named `nyiakeeper-audit`, running `syslog-ng` with its secure-logging module.
  It has a read-only root file system, no capabilities, no network and a non-root user. Its image is
  published with each Nyia release (see "The image", below).
- One Docker volume, `nyiakeeper-audit-data`. It holds the keys, the sealing state and the logs. Only the
  collector and the short-lived `show`, `verify`, `status` and first-start runs mount it. A session never does.
- A second volume, `nyiakeeper-audit-automate`, holds only the socket an outside program writes to. A session never
  mounts it either.
- Two streams. `keeper`: the host (the launcher) sends every record; a session writes nothing. `automate`: an outside
  program such as nyia-automate sends them. `keeper` is what the host saw, `automate` is what that program said (the
  format: [AUTOMATE_CONTRACT.md](AUTOMATE_CONTRACT.md), section 11). Each stream has its own key, seal and logs.
- One log file per month and stream (UTC). An older `audit.log` stays the first part of `keeper`. `show`, `verify` and
  `status` join the files by the record numbers, so a clock set back over a month change does no harm. Nothing is
  deleted or compressed.
- Each entry is encrypted with a key that is derived from the one before it, and the log has one aggregate
  seal. `nyia audit verify` checks the whole log with the tool's own `slogverify`. The derivation starts from a
  first key that is kept in the same volume (see "What `verify` proves").

## The image

An installed Nyia uses exactly one image: `ghcr.io/kaizendofr/nyiakeeper-audit:v<your Nyia version>`. When it is not on
your computer, the next launch fetches it once and says so in one line. After an update or a rollback the version is
another one, so that version's image is fetched, or used when it is still there. Nyia never takes another tag in its
place.

- A fetch never blocks a launch: the whole step has one limit of 120 seconds. After that, or when the registry does not
  answer, you see one warning line, that launch is not recorded, and the next launch tries again. With
  `--require-audit` the launch ends with exit 76 instead.
- Two launches at the same moment: one fetches, the other waits for it within the same limit. While the image is being
  fetched, `nyia audit` commands and other running sessions wait for the audit lock (20 seconds at most), so a session
  that ends in that moment can lose its last record. This can happen once per Nyia version.
- The commands `show`, `verify` and `status` never fetch, and every audit run uses `--pull=never`.
- `NYIA_AUDIT_IMAGE` names another image. It is used as you write it and is never fetched.
- The image carries a contract number. An image without it, or with a lower one than your Nyia needs, is refused with a
  message that says what to do: a launch goes on without the audit (76 with `--require-audit`), and `show`, `verify`
  and `status` stop with exit 1 and read nothing.

## What is recorded, and what is not

Recorded, with the launch id on every record: launch start (assistant, image id, reviewers, network mode,
command mode, the number of mounts and a sha256 of the mount list, a sha256 of the project path), launch end
(exit code, seconds), refusals the host decided (the mount re-check before `docker run`, and one catch-all record when a launch
ends before its launch-start record was sent: a reason from a short fixed list, `pre-start`, `require-audit` or
`interrupted`, plus the exit code, never free text), the verdicts of the plan and review screens that the host reads at the end of a `--reviewer` session (a word, never a reason), and a fact when a mount reaches Docker's storage
(`audit-exposed`). A start-up probe record is written at each launch.

Not recorded in `keeper`: prompts, replies, review text, file names, secrets, tool calls and session transcripts. (The
`automate` stream holds what its writer sends, which can include chat text.) A
`keeper` record is one fixed prefix plus JSON with a closed set of keys, a fixed order and bounded values. A record the
collector does not accept is stored as a `malformed` record with its length and sha256, never its text.
A record over 1024 bytes is stored as an `oversized` record (length and sha256 only).

## What `verify` proves

The first key (`key/hostkey0`) lives in the same volume as the log and the seal. This version has no copy of it
anywhere else. So:

- `verify` detects accidental damage (a cut file, a broken disk) and edits made by someone who cannot recompute
  the seal.
- Someone who can write the volume can decrypt every entry, rewrite ANY record, not only the tail, and
  recompute the seal. `verify` then says OK. The seal does not protect against that party.
- An anchor outside the volume (the seal or the first key kept somewhere the volume writer cannot reach) is not
  in this version. It is a later plan.
- The party this log is built against is the AI CLI in the box. It cannot reach the volume. The host user,
  and anything that runs as them or reaches Docker, can.

## Commands

| Command | What it does |
|---|---|
| `nyia audit show [--stream <keeper\|automate>] [--launch <id>]` | Decrypt and print the records of one stream (default `keeper`), newest last: time, then the JSON record. `--launch` is for `keeper` |
| `nyia audit verify` | Check both streams, one result each. Exit 0 only when both are intact or empty, 1 when one is damaged (`FAILED`) or when the image is refused (no `FAILED`), else 2 when one could not be checked |
| `nyia audit status [--json]` | Running or not, image id, and per stream: log size, entries, malformed records, last verify |
| `nyia audit stop` | Stop the collector. The volume (history and key) stays |

`show`, `verify` and `status` read a copy of the log, so they never change what is recorded. `keeper` is read while
no record is being written. For `automate`, whose writer takes no lock, `show` and `verify` first take the socket away,
wait until the collector has written what it had accepted, copy, and put the socket back; the writer keeps its records
meanwhile. `status` does not hold the writer: its numbers are those of the moment. The collector starts at the first launch, keeps running after the session, and is replaced if it
stops or its image changes. Replacing it keeps the volume, the history and the sealing chain.

A read puts its copy and the decrypted text in a temporary Docker volume, removed at the end. So a read needs, for a
moment, free disk space in Docker's storage of up to twice the size of the log. A large log takes time (about 20 s
for `verify` and `status` and 60 s for `show` at 200 MB on the test machine), and a launch that starts meanwhile
waits up to 20 seconds for the audit lock, then treats the audit as not ready.

## FAILED, or could not run

What to do about `FAILED`: keep the volume, look at the records with `nyia audit show`, and think about what could have
written to Docker's storage (a disk problem, a clean-up tool, somebody with Docker access). Your sessions still work, and
new records are still written; `verify` checks the whole log, so it keeps saying `FAILED`. To start a new log on
purpose, see "Lost state".

`FAILED` (exit 1) means damage: `slogverify` itself reported that entries are changed, missing, out of order, doubled
or not entries at all, or that the seal does not match. A log that was deleted, or its seal, is `FAILED` too. It is never said because of a read problem. When there is such
a proof and the log could also not be read to its end, a second line says that more records may be affected.

Every other problem is `could not run ... try again` (exit 2): no disk space, a read error, a timeout, a Docker error,
a killed run, a log file that cannot be copied. Nothing was decided about the log, and the last verify result shown by
`status` stays as it was. **Do not delete the volume for this**: fix the cause (free disk space, start Docker) and run
the command again. A `could not run` that stays when the disk and Docker are fine is not a clean result: `status` still
shows the older one. `show` then prints nothing rather than a part of the log.

## Settings

- `audit_log=off` (`nyia config global audit_log=off`) switches the recording off. It is read from your global
  config only. A project file cannot switch it off.
- `nyia-<assistant> --require-audit` refuses to launch (exit 76) unless the audit is ready. It also refuses
  when `audit_log=off`, when a mount of the session reaches the audit data, when Docker's data root cannot be
  read (so that check cannot be made), and when the collector does not confirm the launch-start record
  (the session starts only after its record is confirmed; a send waits up to 20 seconds for the host lock, then 3 seconds for the collector).
- Without `--require-audit`, any audit problem is one warning line and the launch goes on, not recorded.
- When the audit is ready, the launch prints one line with its launch id. Use it with
  `nyia audit show --launch <id>`.

"Ready" means: the host sent one probe record and the collector's own counters show one more record written to
the sealed log and none dropped, within 3 seconds of elapsed time (after up to 20 seconds of waiting for the host lock). The exit code of the sender is never used as proof.

## Lost state

At the first start the host writes a marker file in the Nyia home: `audit/marker`, with the creation time of the
volume and the fingerprint of the key. If the marker exists and the volume is missing, has no key file or holds
another key, Nyia never creates a new key. It prints "audit state lost or changed", a `--require-audit` launch is
refused, and any other launch continues without audit.

The marker also holds the fingerprint of the `automate` key. That key is created once, also on a volume that already
has `keeper` history, and only when no file of that stream exists. If it is later gone or another one, the state is lost
for the whole audit: launches are not recorded (`--require-audit` refuses). `show` and `verify` still read `keeper`.

"Lost" is only said when Docker confirms it: there is no such volume (while Docker answers), the key file does not
exist, or the key is another one. When Docker does not answer or the key cannot be read, the message is "the audit
state could not be read; try again" (`nyia audit status` shows the state `unread`). Keep the volume in that case:
the log may be perfectly good.

To start again on purpose (a lost state, or a log that stays `FAILED`): stop the collector with `nyia audit stop`, remove the volume with
`docker volume rm nyiakeeper-audit-data` and delete `audit/marker` in the Nyia home. The old history of both streams
is gone.

## Known limits

- **The first key that `verify` uses is in the same volume as the log.** Anyone who can write the volume can
  rewrite any record and recompute the seal, not only cut the tail. `verify` detects accidental damage and edits
  by someone who cannot recompute the seal. V1 has no anchor outside the volume. A cut tail is detected only
  while the seal file is intact. The untrusted party here is the AI CLI in the box, which cannot reach the volume.
- **A project whose own configuration mounts Docker's storage directory can reach the volume.** Project
  configuration wins (owner rule): Nyia prints one fact line, writes an `audit-exposed` record before the
  session starts, and, with `--require-audit`, refuses the launch. A mount of the Docker socket (`/run`,
  `/var/run`, `docker.sock`) counts too: through it a container can start its own run on the volume.
- Only the usual Docker socket paths count as exposure (`/run/docker.sock`, `/var/run/docker.sock`). A rootless
  daemon socket or a `DOCKER_HOST=unix://...` path is not counted.
- A quoted comma in a `--mount` value (`source="/a,b"`) is not parsed. Nyia does not emit that form.
- The collector checks the shape of a record, not that each kind has all its fields: a `launch-start` without
  an assistant is accepted. Only the host writes records, and it always writes them whole.
- With `--require-audit`, `--reviewer` peers and screens start before the exposure check can refuse. They have
  the same read-only project mounts as before.
- Duplicate keys inside one record cannot be seen by the collector's parser. The only sender builds records
  with `jq` in a fixed key order, which cannot emit one, and the collector's pattern requires that order.
- Rotation is by date only (one file per month and stream). Nothing is deleted or compressed, so the logs grow, and a
  read checks all of them. `nyia audit status` warns when both together are above 1 GB. Retention and export are a
  later plan.
- A send to `automate` that worked does not prove that the record is on disk.
- A collector killed in the middle of a write (`kill -9`, power cut) can leave a stream that stays `FAILED` from then
  on; new records are still written. To start again, see "Lost state" (it starts both streams anew, so keep a copy of
  what `nyia audit show` prints first).
- The key sits in a Docker volume on your own disk: the same trust as the rest of your Docker host.
- A session can lie about itself. That is why it writes nothing: the log holds what the host observed.
- Docker Desktop (macOS, Windows) was not measured.

## Norm checklist

What a logging system is asked to do, and where this one stands. "Met" is about this tool only.

| # | Requirement | State |
|---|---|---|
| 1 | Defined events: who, what, when, outcome | partly (launch, outcome, refusals; no per-action detail) |
| 2 | One trusted time source | partly (the host clock, stamped by the collector) |
| 3 | Log store separate from the logged system | met (own container and volume; see the known limit on Docker's storage) |
| 4 | No edit or delete by ordinary users | partly (a session cannot reach it; the host user can, and can recompute the seal) |
| 5 | Restricted read access | partly (a session cannot reach the volume; the host user can read it, and the key that decrypts the entries is in the same volume) |
| 6 | Administrator actions logged too | not |
| 7 | Protected transport | met (a unix socket inside the volume, no network) |
| 8 | Missing or incomplete logs detected | partly (accidental damage and a cut tail with an intact seal file; not an edit by someone who can write the volume, who can recompute the seal) |
| 9 | Retention and rotation defined | partly (one file per month and stream; no retention, nothing is deleted) |
| 10 | Integrity checks run, result kept | partly (`verify` on demand; the last result is shown by `status`; it has no anchor outside the volume) |
| 11 | Evidence usable later, custody trail | not |
| 12 | Logs reviewed, anomalies alerted | not |
