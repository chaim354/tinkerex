# Vanilla Rails refactor program

Date: 2026-12-09. Five behaviour-preserving refactors, landed as five stacked pull requests.

## Why

A review of the app against the "vanilla Rails" house style found five structural problems,
measured on `main` at `cf501c51`:

| # | Finding | Measurement |
|---|---|---|
| 3 | Controllers carry non-REST actions | `FilesController`: 19 public actions, 2,095 lines; about 45 non-REST actions across 17 controllers |
| 4 | The `Maker::` namespace fights convention | 35 `self.table_name`, 90 `class_name: "Maker::..."` |
| 2 | The domain lives in `app/services` | 144 files, 27,355 lines against 3,472 in `app/models` |
| 1 | Comments outnumber code | 24,551 comment lines against 21,149 code lines in `app/` and `lib/` |
| 8 | The rules need 6,514 lines of prose | `CLAUDE.md` 1,359 plus `docs/invariants/` 5,155 |

## Decisions the owner made (2026-12-09)

- **Namespace:** remove `Maker` everywhere: constants, tables and API paths.
- **Services:** full reshape into model behaviour, not a directory move.
- **Landing:** five stacked pull requests, opened in order, merged by the owner in order.

## Order, branches and what each one may assume

The five touch the same files, so they are strictly sequential. Each branch is cut from the one
before it.

| PR | Branch | Fix | Depends on |
|---|---|---|---|
| 1 | `claude/rest-controllers` | 3 | `main` |
| 2 | `claude/drop-maker-namespace` | 4 | PR 1 |
| 3 | `claude/models-not-services` | 2 | PR 2 (final names) |
| 4 | `claude/comments-say-why` | 1 | PR 3 (final locations) |
| 5 | `claude/invariants-diet` | 8 | PR 4 |

Rules for every PR:

- Behaviour does not change. No test is deleted or weakened to get a green run; tests move with the
  code they cover.
- Bare `bin/ci` is green, with equal RUN counts on the three backend legs.
- A path, class or method that moves has every citation of it updated in the same PR (`CLAUDE.md`,
  `docs/invariants/`, comments, tests). Section anchors are never renumbered. `CLAUDE.md` never
  grows past its line ceiling.
- Each PR gets its arc filed with `bin/log arc --from-pr`.

## PR 1: controllers expose only the seven REST actions

Every non-REST action becomes a REST action on a resource controller of its own.

**URLs, HTTP verbs and route helper names do not change.** The browser JavaScript, the addon
bundles and the test suite all address these endpoints by URL or helper, so keeping them fixed is
what makes the PR verifiable by the existing suite. Where a resourceful declaration would change a
URL or a helper name, the route stays explicit and points at the new controller's REST action.

Mapping (controller names are the implementer's to refine; the shape is fixed):

| Today | Becomes |
|---|---|
| `files#thumbnails` | `Files::ThumbnailsController#index` |
| `files#scan_status`, `files#rescan` | `Files::ScansController#show`, `#create` |
| `files#begin_upload`, `#finalize_upload` | `Files::UploadsController#create`, `#update` |
| `files#blob` | `Files::BlobsController#show` |
| `files#embed`, `#geometry`, `#inspector` | `Files::EmbedsController`, `GeometriesController`, `InspectorsController`, each `#show` |
| `files#history`, `#history_blob`, `#restore` | `Files::HistoriesController#show`, `Files::RevisionsController#show`, `Files::RestoresController#create` |
| `files#rename`, `#move` | `Files::RenamesController#update`, `Files::MovesController#update` |
| `files/unpacks#finish` | its own controller, `#create` |
| `tools/addons#service`, `#states`, `#revisions`, `#file`, `#asset` | one `Tools::Addon*Controller` each |
| `tools/home#new_menu`, `#open_with`; `tools/materials#measure` | one controller each |
| `projects#unarchive`, `#preview`, `#publishing` | `Projects::*Controller` each |
| `projects/attachments#relocate`, `bom_lines#consume`, `layouts#yaml/#parse/#preview` | one controller each |
| `welcome#choose/#tour/#skip/#new_project/#create_project/#files/#done` | `WelcomeController#show` plus `Welcome::*Controller` |
| `inventory_items#adjust`, `trash#restore`, `repo_commits#head_blob` | one controller each |
| `library_browse#children`, `#create_folder` | two top-level controllers; `LibraryBrowseController` goes |
| `settings/users#reset_password/#set_admin/#revoke_device`, `settings/library#children` | one controller each |
| `public/files#view/#geometry/#embed/#preview` | `Public::Files::*Controller`, on `Public::BaseController` |
| `v1` `collections#items/#add_item/#remove_item`, `inventory_items#adjust/#transactions/#low_stock`, `boms#rollup`, `devices#login` | one controller each, on `V1::BaseController` |

Shared behaviour moves to a concern or base class, never a copy: the three `rescue_from` handlers
that `CLAUDE.md` §14a says are "mapped once" stay mapped once. A new nested module must never
shadow a top-level namespace (`Settings::Library` would capture `Library::RootChangeJob`).

Devise callbacks (`openid_connect`, `failure`) and `after_sign_in_path_for` are framework hooks,
not actions, and stay.

## PR 2: no `Maker`

- **Ruby:** `Maker::X` becomes `X`; every `app/*/maker/` directory flattens into its parent;
  `V1::Maker::*` becomes `V1::*`. A collision table is produced before any rename.
- **Tables:** one reversible migration renames the 35 `maker_*` tables and rewrites the stored
  class names in `attachable_type`, `taggable_type`, `taskable_type`,
  `active_storage_attachments.record_type` and `action_text_rich_texts.record_type`.
- **API:** `/v1/<resource>` becomes canonical. `/v1/maker/<resource>` stays routed to the same
  controllers as a deprecated alias, because an installed desktop client cannot be upgraded in step
  with a server; the alias goes when a client release on the new paths has shipped.
- **Not renamed:** names on disk (`.maker-tmp-`), the addon SDK's import path (part of addon API
  v1), CI runner labels, CSS classes and data attributes.
- **Deploy notes:** jobs already queued under a `Maker::*Job` class name fail after the deploy
  (the recurring ones re-enqueue themselves); requests served by the old container during the
  switchover fail against renamed tables. The migration is rehearsed on a copy of the live share
  database before the PR opens.
- The matching `tinkerex-client` change is a separate PR in that repository.

## PR 3: models, not services

- `app/services` is deleted. Domain objects, Active Record or plain, live in `app/models`.
- A verb object becomes a method on the record it acts on. Its implementation lives in a concern or
  in a plain object nested under that model, reached only through the model method.
- The large objects (`ProjectIntake`, `PublicProject`, `Library::Reconciler`, `LayoutDocument`) are
  split by responsibility.
- Storage adapters, preview parsers and MCP tools stay plain objects; they are not record
  behaviour.
- Planned in detail after PR 2, because every target name depends on it.

## PR 4: comments say why

Scope: `app/`, `lib/`, `config/routes.rb`. Test comments are out of scope.

- **Keep:** the rule, the reason for it, and what breaks if it is undone. Section citations.
- **Cut:** dates, stage, task and PR ids, "was X until", retractions, the story of how a bug was
  found, restatements of the code, and anything describing code that no longer exists.
- Sentence case replaces capitals used for emphasis.
- Nothing is copied elsewhere first: the removed text stays in git history.

## PR 5: the invariants docs

- The same keep and cut rule applied to `CLAUDE.md` and `docs/invariants/`.
- Rules that PRs 1 to 3 made unreachable are deleted.
- The `CLAUDE.md` line ceiling in `test/docs_hygiene_test.rb` ratchets down to the new size.

Most of these rules describe three storage backends and a polling scan, which this program does
not simplify. Expect the docs to get shorter, not to stop being needed.

## Out of scope

Reducing the number of storage backends, folding the sync server back in, the test suite's size and
style, and replacing Devise.
