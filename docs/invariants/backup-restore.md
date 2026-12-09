# Invariants — backup and restore (CLAUDE.md §14i)

> This is CLAUDE.md's §14i. It binds when you touch `ops/backup-db.sh`, `bin/backup-db`,
> `bin/restore-db`, `bin/backup-status`, or `bin/backup-cron-install`, and not at all otherwise.
> The `§14i` anchor in CLAUDE.md is a stub pointing here. `docs/guides/DEPLOY.md` §6 restates these
> for operators.

> **Nothing in `bin/ci` can go red for any line below.** This is shell, cron and docs; the five
> scripts' only gate, `test/ops_backup_table_test.rb`, holds their destination table to the Kamal
> config and to its readers and checks none of these rules. Their shared failure mode is *you find
> out when you need a restore*.
> **Only cross-file rules are here.** The single-site ones (`tar --anchored`, `docker ps -a`,
> `--keep` ≥ 1 and its deliberate divergence from §14a, `ping.env` parsed-never-sourced, the Active
> Storage blobs in the archive) carry their argument inside `ops/backup-db.sh`, beside the line you
> would edit to break them or in its header; `docs/guides/DEPLOY.md` §6 restates them for operators.
> Prove a change against stubs, never the live NAS or a real volume; the stubbed-box harness is
> described in the record (`bin/log search "backup"`, CLAUDE.md §11).

- **`ops/backup-db.sh` is the only implementation, and `bin/backup-cron-install` is the only thing
  that writes the installed copy.** `bin/backup-db` pushes to a per-run temp path. If it wrote
  `~/tinkerex-ops/backup-db.sh` instead, every ad-hoc run — including the pre-restore one inside
  `bin/restore-db`, fired mid-incident — would silently replace what cron executes that night with
  whatever is in that person's checkout.
- **A `--to-stdout` run never pings, in either direction — and the vanished-container arm sits above
  the `$TO_STDOUT` branch, so it must opt out itself.** An ad-hoc `up` papers over a nightly dead for
  a week; an ad-hoc `down` marks the nightly failing over a backup to someone's laptop. The failure
  is still reported, by exit status, to whoever is standing there.
- **`--to-volume` refuses a volume with no device option, because a missing volume is not an error to
  Docker** — `docker run -v name:/dst` **creates** it, plain-local, on the VM's own disk. The job then
  writes into the disk the array exists to avoid, verifies its own archives there, and pings green,
  while `bin/backup-status` reads the same recreated name and calls it healthy. The installer compares
  the exact device (it knows `BACKUP_NAS`); the nightly is handed only a name and asks the weaker
  sufficient question — do **not** thread the path through the crontab line, where a bare `%` is a
  newline and this box has a share whose name contains a space.
- **The argument guards exit before any ping; the volume guard pings `down`. Do not harmonise them.**
  A bad `--keep` is a typo from someone still at the keyboard, and a monitor event for a run that
  never started is noise. A volume that no longer points at the array will fail unattended at 03:30
  with nobody watching — knowable now, like the vanished container, so it is said now.
- **The rehearsal verify runs as the container's own `Config.User`, never `--user 0`.** Root reads a
  file whatever its mode, so a root verify cannot fail on file ownership, the one thing `--into`
  exists to test. It does **not** boot the app and must not claim to: a bare `docker run` has no
  `RAILS_MASTER_KEY` and no `LIBRARY_*`, so `LibraryBackendCheck` (§14a) refuses and the failure says
  nothing about the archive.
- **`--no-pre-backup` exists, and the default stays fatal.** The reasons `bin/backup-db` fails — a
  corrupt database, a container that will not start — are the reasons you are restoring, so the
  safety net could block the emergency it exists for; but making a failed pre-backup non-fatal
  restores over a state nobody preserved. The refusal names the flag instead.
- **`bin/backup-db` and `bin/restore-db` count whichever spelling of a table a snapshot has**
  (`projects` or `maker_projects`, and likewise `models`/`previews` in `bin/backup-db`), because they
  read boxes and archives from before and after the `DropMakerPrefix` migration. Hard-coding one
  spelling makes the row-count check error on the other. `bin/restore-db`'s check after a restore
  handles both too: it asks the running container for `Project` or, on an image from before the
  rename, `Maker::Project`.
- **The schedule's timezone is asserted, not pinned with `CRON_TZ`.** A crontab time is a local time
  and a stock Ubuntu VM is `Etc/UTC`, which fires the documented 03:30 at 23:30 Eastern with nothing
  looking wrong. `CRON_TZ` is worse: a cron that does not implement it (busybox; it is not POSIX)
  parses the line as an ordinary environment assignment and ignores it — a guard that silently does
  nothing. The installer reads the zone back and refuses *before* touching anything;
  `bin/backup-status` re-reads the box's zone, but the line records none — so it compares against its
  own `BACKUP_TZ` default, and a zone accepted at install reads as a mismatch.
- **The archives are unencrypted on a guest-writable CIFS share, and that is a recorded decision, not
  an oversight** — readable *and deletable* by anyone on the LAN. Accepted for a home LAN; the
  catalog and every preview blob are in the clear. Revisit before this box is reachable from anywhere
  else, alongside at-rest encryption (§12.2), which is the same question one layer down.
  `docs/guides/DEPLOY.md` §6 states what each alternative costs.
