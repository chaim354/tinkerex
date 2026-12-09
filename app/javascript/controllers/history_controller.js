import { Controller } from "@hotwired/stimulus"

// What happened to this file, in the repository the maker brought — fetched after the page renders,
// and rendered here.
//
// EVERYTHING THIS PANEL DOES IS SUBORDINATE TO ONE RULE: IT MAY NOT SAY A FILE HAS NO HISTORY
// UNLESS THE SERVER SAID `stopped: "exhausted"`. Path filtering is sparse — 1 of the last 50
// commits touched README.md in the measured repository, against 28 of all 333 (tinkerex#178, spec
// part 3) — and the walk is capped because an uncapped one measured 4,917 ms over the live CIFS
// mount. So an empty `entries` is the ORDINARY answer for a file that has been changed plenty, and
// "this file has no history" is a claim this panel is almost never entitled to make. Every other
// stopping condition gets "no changes in the last N commits" plus a way to look further, which is
// the true statement and also the useful one.
//
// A FAILED FETCH IS NOT AN EMPTY HISTORY EITHER, and that is the same rule wearing a different
// hat: a panel that renders nothing when the request fails tells the maker exactly the lie above,
// with nothing anywhere to contradict it. Every path out of `load` writes a sentence.
//
// IT IS FETCHED RATHER THAN SERVER-RENDERED because the file page must not wait on a git walk —
// ~104 ms cold for a capped one, seconds for a deep one (spec part 3 rule 2). The mount carries
// only URLs; there is nothing here at first paint but "Loading history…".
//
// THE TWO TEMPLATED URLS CARRY A 40-ZERO PLACEHOLDER OID, because both routes constrain `:oid` to
// hex and a route constraint binds URL GENERATION as well as recognition — a readable placeholder
// raises UrlGenerationError when the view renders. Substituting it here is what makes one mount
// serve every row. A node_id is a UUID, whose longest possible run of zeros is 12, so the
// placeholder cannot collide with the id already in the path.

// THE THREE CODES THAT MEAN THE WALK NEVER RAN. Each arrives with a `reason` sentence from
// Files::HistoriesController#no_history, and not one of them has established anything about this file's
// history — so each renders as that sentence and nothing else. `exhausted` is deliberately NOT a
// member here and must never become one: it is the single code that licenses the empty state below.
const NOT_WALKED = ["no_repo", "no_worktree", "unavailable"]

// A version this panel will not inline. The history endpoint serves a blob as text/plain whatever
// it holds — the panel mounts for ANY file in a repository, not only a text one — so a 40 MB STL
// would otherwise be one View click away from a wedged tab. Checked against Content-Length BEFORE
// the body is read, so the bytes are never pulled at all.
const MAX_INLINE_BYTES = 512 * 1024

export default class extends Controller {
  static targets = ["rows"]
  static values = { url: String, blobUrl: String, restoreUrl: String, workUrl: String }

  connect() {
    this.disconnected = false
    this.abort = new AbortController()
    this.load()
  }

  disconnect() {
    this.disconnected = true
    this.abort?.abort()
  }

  // `walkLimit` undefined asks for the server's default; a number is what "Look further" doubles.
  async load(walkLimit) {
    let data
    try {
      const url = walkLimit ? `${this.urlValue}?walk_limit=${walkLimit}` : this.urlValue
      const res = await fetch(url, {
        credentials: "same-origin",
        headers: { Accept: "application/json" },
        signal: this.abort.signal
      })
      if (!res.ok) throw new Error(`history failed (${res.status})`)
      data = await res.json()
    } catch (e) {
      if (this.disconnected) return
      // SAYS SO, rather than leaving the panel empty. See the header: an empty panel reads as
      // "this file has no history", which is the one thing this code exists not to claim.
      this.rowsTarget.replaceChildren(this.note("History could not be loaded. Reload the page to try again."))
      return
    }
    if (this.disconnected) return

    this.render(data)
  }

  // The whole panel, from one response. Public because these render rules are the thing worth
  // pinning and several of the states below are ones a share deployment cannot produce on demand —
  // repo_history_test.rb feeds this method those responses directly, in a real browser.
  render(data) {
    const entries = data.entries ?? []

    if (NOT_WALKED.includes(data.stopped)) {
      this.rowsTarget.replaceChildren(this.note(data.reason || "History is not available here."))
      return
    }

    const restorable = data.restorable === true
    const list = document.createElement("ul")
    list.className = "history-list"
    for (const entry of entries) list.append(this.rowFor(entry, restorable))

    const parts = []
    if (entries.length) parts.push(list)
    const note = this.noteFor(data, entries.length)
    if (note) parts.push(note)
    this.rowsTarget.replaceChildren(...parts)
  }

  // WHAT THE PANEL IS ENTITLED TO SAY ABOUT WHAT IT DID NOT FIND.
  //
  //   exhausted   — the walk reached the root commit, so silence about older changes is TRUE, and
  //                 this is the only branch that may say the file has none.
  //   limit       — the list filled up. More changes certainly exist and a DEEPER walk would not
  //                 reveal them, because the limit that stopped this one was the list's, not the
  //                 walk's — so no "Look further" here; the repository page is that door.
  //   walk_limit  — we stopped looking. Say how far we looked, and offer to look twice as far.
  //   anything else — an unrecognised code is treated as "we stopped looking" ON PURPOSE: the safe
  //                 direction for a code this panel has not heard of is the modest claim.
  noteFor(data, count) {
    if (data.stopped === "exhausted") {
      return count ? null : this.note("No earlier history for this file.")
    }

    if (data.stopped === "limit") {
      return this.note(`Showing the ${count} most recent changes to this file.`)
    }

    const walked = data.walked ?? 0
    const note = this.note(count
      ? `Only the last ${walked} commits were searched — there may be older changes.`
      : `No changes to this file in the last ${walked} commits.`)
    // DOUBLES WHAT WAS ACTUALLY WALKED rather than incrementing a counter of its own, so a second
    // click reaches four times as far — and the control disappears of its own accord, because once
    // the walk runs out of commits the server answers `exhausted` and this branch is not taken.
    const deeper = document.createElement("button")
    deeper.type = "button"
    deeper.className = "linkbtn"
    deeper.textContent = "Look further"
    deeper.addEventListener("click", () => {
      this.rowsTarget.replaceChildren(this.note("Looking further…"))
      this.load(Math.max(walked, 1) * 2)
    })
    note.append(" ", deeper)
    return note
  }

  rowFor(entry, restorable) {
    const row = document.createElement("li")
    row.className = "history-row"
    row.dataset.oid = entry.oid

    const head = document.createElement("div")
    head.className = "history-row-head"
    head.append(
      this.span("history-oid mono", entry.short_oid),
      this.span("history-subject", entry.subject || "(no message)"),
      this.meta(entry)
    )

    const detail = document.createElement("div")
    detail.className = "history-detail"

    const actions = document.createElement("span")
    actions.className = "history-actions"
    actions.append(
      this.action("View", () => this.toggle(detail, "view", () => this.viewPanel(entry))),
      this.action("Diff", () => this.toggle(detail, "diff", () => this.diffPanel(entry)))
    )
    // HIDDEN, NOT DISABLED, WHEN THE SERVER SAYS THIS FILE CANNOT BE RESTORED. `restorable` answers
    // "is this repository on a filesystem this box can write to and then commit from" — where it is
    // false there is nothing the maker could do to make the button work, and an affordance that can
    // never succeed is worse than no affordance. It is read off the response rather than assumed
    // from the panel having rendered at all, so it stays right if that gate is ever loosened.
    if (restorable) {
      actions.append(this.action("Restore", (button) => this.restore(entry, button, detail)))
    }
    head.append(actions)

    row.append(head, detail)
    return row
  }

  // One detail panel per row, and clicking the same action again closes it.
  async toggle(detail, kind, build) {
    if (detail.dataset.open === kind) {
      detail.dataset.open = ""
      detail.replaceChildren()
      return
    }
    detail.dataset.open = kind
    detail.replaceChildren(this.note("Loading…"))
    const built = await build()
    // The row may have been closed, or another action opened, while this was in flight.
    if (this.disconnected || detail.dataset.open !== kind) return
    detail.replaceChildren(built)
  }

  async viewPanel(entry) {
    let res
    try {
      res = await fetch(this.oidUrl(this.blobUrlValue, entry.oid), {
        credentials: "same-origin", signal: this.abort.signal
      })
      if (!res.ok) throw new Error(`fetch failed (${res.status})`)
    } catch (e) {
      return this.note("That version could not be loaded. Try again in a moment.")
    }

    const tooBig = this.oversize(res)
    if (tooBig) return tooBig

    const text = await res.text()
    // A NUL BYTE IS THE CHEAP, HONEST BINARY TEST — the same one `grep` uses. The endpoint labels
    // every blob text/plain because git records no type, so this is the only place that can
    // notice, and a binary in a <pre> renders as pages of replacement characters.
    if (text.includes("\u0000")) return this.rawLink("This version is binary.", entry)

    const pre = document.createElement("pre")
    pre.className = "history-blob"
    pre.textContent = text
    return pre
  }

  // Hands the diff to diffview_controller — the commit box's own diff, whose "original" side is any
  // URL. Here that is this file's bytes at this commit; there it is HEAD's. Both diff against the
  // SAME working-tree blob endpoint, so the two surfaces cannot disagree about what is on disk.
  //
  // NO `ext` VALUE, so the diff renders as plain text with line numbers: this mount carries URLs
  // and no file name. That is codemirror_languages' own default for an unknown extension, and it is
  // deliberately not guessed at from the page's heading.
  async diffPanel(entry) {
    const res = await fetch(this.oidUrl(this.blobUrlValue, entry.oid), {
      method: "HEAD", credentials: "same-origin", signal: this.abort.signal
    }).catch(() => null)
    if (res?.ok) {
      const tooBig = this.oversize(res)
      if (tooBig) return tooBig
    }

    const mount = document.createElement("div")
    mount.className = "history-diff"
    mount.dataset.controller = "diffview"
    // `head-url` is diffview's name for the ORIGINAL side, and it keeps that spelling because
    // renaming a Stimulus value means editing every view that sets it. What it MEANS is "the older
    // of the two blobs" — see that controller's header.
    mount.dataset.diffviewHeadUrlValue = this.oidUrl(this.blobUrlValue, entry.oid)
    mount.dataset.diffviewWorkUrlValue = this.workUrlValue
    return mount
  }

  // ASKED BEFORE THE POST, AND THE QUESTION NAMES WHAT IS LOST. Files::RestoresController#create writes the
  // old bytes over the working copy with `replace: true`, and the page then reloads, so whatever the
  // editor above holds unsaved goes with it. The restore itself is a pending edit and one click from
  // undone (git-editing.md, "Restore writes a pending edit"); the unsaved text in the editor is not,
  // which is why this asks and Trash's restore, which loses nothing, should not. `window.confirm`
  // rather than a custom dialog, so the system tests answer it with accept_confirm/dismiss_confirm.
  async restore(entry, button, detail) {
    const when = entry.at_label || `commit ${entry.short_oid}`
    if (!window.confirm(`Restore the version from ${when}? This replaces the current file and any unsaved edit.`)) return

    button.disabled = true
    try {
      const res = await fetch(this.oidUrl(this.restoreUrlValue, entry.oid), {
        method: "POST",
        credentials: "same-origin",
        // NOT FOLLOWED. A restore answers 302 back to this page, and following it inside the fetch
        // would consume the flash here — so the reload below would land on a page with nothing to
        // say about what just happened. An unfollowed same-origin redirect arrives as an opaque
        // response: type "opaqueredirect", status 0, body unreadable, which is all this needs.
        redirect: "manual",
        headers: {
          Accept: "application/json",
          "X-CSRF-Token": document.querySelector("meta[name=csrf-token]")?.content ?? ""
        },
        signal: this.abort.signal
      })
      if (res.type === "opaqueredirect" || res.ok) {
        // THE MAKER ALREADY SAID YES TO LOSING THE UNSAVED EDIT, in the confirm above, so the
        // editor's own leave-guard (editor_controller.js) is told to stand down rather than ask a
        // second time in the browser's "Leave site?" words.
        document.dispatchEvent(new CustomEvent("editor:discard"))
        return window.location.reload()
      }

      // A REFUSAL IS A SENTENCE THE SERVER WROTE, and both of its cases are ordinary clicks rather
      // than mistakes: the panel lists HEAD's commit, whose bytes are usually exactly what is on
      // disk, and an old version can be over the editor's size ceiling. ONLY IN THE APP'S OWN SHAPE,
      // `{ ok: false, error }` (FileEditing#render_save_error): Rails' exception pages answer JSON
      // with an `error` key too ("Internal Server Error", "Unprocessable Content"), and those are not
      // sentences for a maker (editor_controller.js#refusal, the same rule).
      const body = await res.json().catch(() => ({}))
      const said = body?.ok === false && body.error ? body.error : null
      detail.dataset.open = "error"
      detail.replaceChildren(this.note(said ?? "That version was not restored. Try again in a moment."))
    } catch (e) {
      if (this.disconnected) return
      detail.dataset.open = "error"
      detail.replaceChildren(this.note("That version was not restored: the server could not be reached. Try again in a moment."))
    } finally {
      button.disabled = false
    }
  }

  // --- small builders ---

  oversize(res) {
    const length = Number(res.headers.get("content-length") ?? 0)
    return length > MAX_INLINE_BYTES ? this.note("That version is too large to show here.") : null
  }

  rawLink(message, entry) {
    const p = this.note(`${message} `)
    const link = document.createElement("a")
    link.href = this.oidUrl(this.blobUrlValue, entry.oid)
    link.textContent = "Open the raw bytes"
    p.append(link)
    return p
  }

  oidUrl(template, oid) {
    return template.replace("0".repeat(40), oid)
  }

  action(label, handler) {
    const button = document.createElement("button")
    button.type = "button"
    button.className = "linkbtn"
    button.textContent = label
    button.addEventListener("click", () => handler(button))
    return button
  }

  span(className, text) {
    const el = document.createElement("span")
    el.className = className
    el.textContent = text ?? ""
    return el
  }

  note(text) {
    const p = document.createElement("p")
    p.className = "muted history-note"
    p.textContent = text
    return p
  }

  // WHO AND WHEN, AND THE WHEN IS THE SERVER'S WORDS. `at_label` is ApplicationHelper#time_label's
  // absolute form in the app's one zone (Files::HistoriesController#show), so this row reads like every
  // other timestamp in the app; it used to be the browser's toLocaleString(), a fourth clock in a
  // fourth format (UX audit D1). The ISO instant rides in `datetime`, as time_at's does. No label,
  // no <time>: an entry without one shows its author alone rather than a guess.
  meta(entry) {
    const meta = this.span("history-meta muted", entry.author)
    if (entry.at_label) {
      const at = document.createElement("time")
      at.dateTime = entry.time ?? ""
      at.textContent = entry.at_label
      meta.append(entry.author ? " · " : "", at)
    }
    return meta
  }
}
