# Invariants — deploy secrets (CLAUDE.md §14g)

> This is CLAUDE.md's §14g. It binds when you touch `.kamal/secrets*`, `bin/secret`,
> `bin/secrets-preflight`, `config/deploy*.yml`, or an accessory's env, and not at all otherwise.
> The `§14g` anchor in CLAUDE.md is a stub pointing here. `docs/guides/DEPLOY.md` is the
> operator-facing companion.

- **Kamal cannot notice an unreadable secret, so `bin/secrets-preflight` is not optional.** It
  expands `$(…)` in `.kamal/secrets*` through Ruby **backticks, which discard exit status** — a
  locked vault makes `bin/secret` exit 1, the substitution yields `""`, and `Kamal::Secrets#[]`
  returns that empty string **without raising**. A *missing* key raises; an *empty* one does not,
  so the failure surfaces later and elsewhere (an empty `KAMAL_REGISTRY_PASSWORD` becomes a
  confusing `docker login` error). Verified against kamal 2.12.0.
- **Secrets are per-destination, and `.kamal/secrets` is the *base* file, not a shared one.** Kamal
  reads `[secrets-common, secrets.<dest>]`, so anything added to `.kamal/secrets` is invisible
  under `-d`. One name can hold a different credential per destination, which `secrets-common`
  cannot express. The tree has no live example of that today; the rule stands.
- **Only universally-required keys may live in `secrets-common`.** `InlineCommandSubstitution` runs
  every `$(…)` in a parsed file **eagerly**, not lazily per key, so a credential parked there makes
  `-d share` shell out for something a share container never holds. Guarded in
  `test/deploy_hygiene_test.rb`, which is **static** (no vault needed, passes on a bare runner).
- **`op read` needs no second code path for unattended runs** — it uses `OP_SERVICE_ACCOUNT_TOKEN`
  when set and desktop/biometric auth when not. Items live in the **`tinkerex` vault, never
  `Personal`**: 1Password *refuses* to grant a service account access to a Personal/Private vault,
  so `op://Personal/…` failing is by design, not a broken vault.
- **Every secret failing at once means the token expired — don't debug the repo.** The token
  reaches the process through the environment and so is invisible to this tree: nothing here can
  be edited to fix it, and `git log` will show nothing that broke it. Re-mint per `docs/guides/DEPLOY.md`.
  **One secret failing is the opposite diagnosis** — a wrong ref or field name in that single
  `.kamal/secrets*` line. `bin/secrets-preflight --all` tells the two apart at a glance, and prints
  which auth path is in use.
- **Never `op read "$ref" 2>&1 >/dev/null`** — the redirection order leaks the value (`2>&1` points
  fd2 at the captured stdout *before* `>/dev/null` moves fd1). `bin/secret` keeps the value on fd1
  only.
- **`kamal deploy` builds from a clone of `HEAD` and leaves uncommitted work out, with a notice and
  no refusal.** This repo sets no `builder.context`, which is what makes Kamal clone (2.12.0:
  `Configuration::Builder#git_clone?`; the notice is a yellow `say "Building from a local git clone,
  so ignoring these uncommitted changes"` in `cli/build.rb`). So a fix you have not committed is NOT
  in the image, and the deploy is green over the old code. Check `git status` first.

- **An accessory's secrets are required by every destination, because `accessories:` is never
  overlaid.** A destination overlay (`deploy.<dest>.yml`) can override `env:`, `servers:` and the
  rest, but the `accessories:` block is merged from the base file for all of them — so
  `SECRET_KEY_BASE` and `SYNC_ADMIN_TOKEN` on the `sync` accessory are structurally required by
  base, share, s3 and ovh alike (verified against `Kamal::Configuration.raw_config` for all four).
  That makes `.kamal/secrets-common` the right home for an accessory-only secret.
  **`SYNC_ADMIN_TOKEN` is the deliberate exception and is repeated per-destination instead**, on instruction: the
  base maker app (the `chunk_remote` destination) sends it as well as the accessory receiving it,
  and both sides must resolve the same 1Password item or the far side answers 503. **When an overlay
  redeclares `env.secret`,** that array replaces the base's, dropping `SYNC_ADMIN_TOKEN` from the
  app's own env — correct for a destination whose app does not send it — but the key must stay
  defined in that destination's `.kamal/secrets.<dest>`, because the accessory still requires it.
  Removing it from the secrets file is what goes red.
- **An accessory has no proxy registration unless you give it one, which breaks any tool that probes
  health by Host header.** A probe like `curl -H "Host: <dest>.tinkerex.local" http://localhost/up`
  404s for an unproxied accessory and reports "no answer" for a healthy server. Probe an accessory
  from inside it (`docker exec tinkerex-sync curl localhost:3000/up`). `sync` now carries a `proxy:`
  block (the device door, `sync.tinkerex.{local,home}`); the rule stands for every accessory without
  one, and the in-container probe stays right for `sync` too — a restore must not report failure
  because kamal-proxy or a registration is down. A health check written for the app tier silently
  means something else at the accessory tier.
- **A `proxy:` block added to a running accessory is deployed with `kamal accessory start`, never
  `reboot`.** `reboot` is prepare → pull → `stop` → remove_container → boot, and kamal 2.12's `stop`
  deregisters a proxied accessory with `kamal-proxy remove <service>` after `docker container stop`.
  For a service that has never been registered the remove answers "service not found", SSHKit
  aborts, and the container is left STOPPED with nothing rebooting it. Recover with
  `bin/kamal accessory start sync` (it starts the same container and runs `kamal-proxy deploy`).
  Once the service exists `reboot` works. `boot` is no alternative: it skips a host whose container
  exists.
