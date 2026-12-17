import { Controller } from "@hotwired/stimulus"
import Sortable from "sortablejs"

// THE PAGE EDITOR (2026-09-09; spec docs/superpowers/specs/2026-09-09-page-editor-design.md §5).
//
// THE DRAFT LIVES IN THE SLOTS. Every `.panel-slot` carries data-key/-hidden/-width/-view/-title/
// -intro (projects/_panel_slot.html.erb); this controller reads the draft off them and writes each
// change back to them, so there is no second copy of the layout to fall out of step, and the DOM
// order of the slots IS the draft's order. Save serialises the slots into the form's hidden field;
// the drawer's text is whatever the server rendered for that same serialisation.
//
// THE BROWSER NEVER PARSES OR EMITS YAML (spec decision 2): the drawer refreshes by posting the
// draft to `yamlUrl` and Apply posts the text to `parseUrl`; both answer from the one grammar,
// Project::LayoutDocument. A view change fetches that panel's body from `panelUrl` so the preview is
// the real tiles, list or browser.
//
// SORTABLE RUNS IN FALLBACK MODE (`forceFallback: true`): native HTML5 drag events cannot be driven
// by Selenium, so the browser suite could not prove dragging at all with them, and the fallback is
// also what makes touch work the same on every platform. (A pinned Publish slot was filtered out of
// dragging until Publish left the page for the edit area's Publishing tab, 2026-10-26.)
//
// A TAB IS A SEPARATOR SLOT IN THE SAME LIST (2026-09-09, tabs; spec §6): `data-kind="tab"` and
// `data-name` are its whole draft and it drags by the same handle. "Add tab" clones
// projects/_tab_template's `<template>` (the server's markup, never a second copy built with
// `createElement`) and lands it at the BOTTOM — a new separator at the top
// would put every panel into one tab. Delete removes the
// separator alone. The count hint under each tab is recomputed on every change. A separator moves
// by its own Up/Down too (projects/_tab_slot), so a tab is never drag-only.
//
// THE DRAFT IS NOT DROPPED WITHOUT A QUESTION (2026-11-02, the UX audit's B1). Four ways used to
// drop it silently, and each has its own answer here:
//   * LEAVING BY A LINK. `isDirty()` compares the draft with the one the page loaded with, so a drag
//     that lands where it started, or a Hide undone by Show, is not a change. While it differs,
//     `turbo:before-visit` asks LEAVE_QUESTION — which covers Done, Cancel, the edit area's other
//     two tabs, the rail and every other Turbo link with one listener rather than a confirm per
//     control. Reset is the one exit that already asks its own question, so its form marks the
//     draft discarded once that question is answered (`discard`).
//   * LEAVING THE DOCUMENT — a reload, a closed tab, a typed address, AND BROWSER BACK. The guard
//     cancels `beforeunload`, and the browser draws its own "Leave site?" (browsers draw it only
//     once the page has been interacted with, which a dirty draft implies). Back reaches this only
//     because the editor is always a whole document (projects/_layout_bar's
//     `turbo-visit-control: reload`): rendered into the page a Turbo link came from, Back was a
//     Turbo restoration visit, which fires neither event. Measured, not assumed: the test Chrome
//     draws no beforeunload dialog at all, so page_editor_test.rb asserts the cancelled event.
//   * A REFUSED SAVE. Save posts the draft itself and reads a JSON answer (`submit`): a refusal
//     becomes an alert on THIS page with the draft still in it. The form's own submit — a redirect
//     that reloaded the saved layout over every unsaved change — is what Projects::PanelsController
//     still answers for a request that is not ours (no Accept: application/json).
//   * A TURBO CACHE RESTORE. The page is exempt from Turbo's snapshot cache, so Back after leaving
//     with a draft shows the saved layout, not the abandoned draft looking as if it had been saved.
//
// EVERY MESSAGE THIS EDITOR RAISES IS AN ALERT (B2): `toast()` takes a kind, and a refusal, a cap
// or a preview that did not load is `flash-alert`, which components.css
// labels "Problem" and which stays until dismissed. A `flash-notice` reads "Done" — the wrong word
// in front of "Not saved".
const YAML_DEBOUNCE_MS = 200
const LEAVE_QUESTION = "Leave the page layout without saving?"
const AUTOMATIC_COVER = "Chosen automatically: after Save, the page picks a cover from the project's files."
// Project::LayoutDocument mints `tab:new-N` for a pasted tab from its own `next_new_index`, so the
// browser's counter reads the same shape off the page (`highestNew`).
const NEW_KEY = /^tab:new-(\d+)$/
const TEMPLATE_KEY = "tab:new-__N__"

export default class extends Controller {
  static targets = ["grid", "slot", "form", "draft", "drawer", "yaml", "notes", "copy",
                    "tabTemplate", "page", "coverName", "tabCount"]
  static values = {
    yamlUrl: String, parseUrl: String, panelUrl: String,
    tabCap: { type: Number, default: 8 }
  }

  connect() {
    this.sortable = Sortable.create(this.gridTarget, {
      handle: ".panel-strip-handle",
      draggable: ".panel-slot",
      ghostClass: "panel-slot--ghost",
      forceFallback: true,
      fallbackTolerance: 3,
      animation: 120,
      onEnd: () => this.changed()
    })
    this.countTabs()

    // THE BASELINE IS READ ONCE, HERE, off the slots the server rendered — the same `draft()` Save
    // posts, so "dirty" means exactly "Save would write something different".
    this.leaving = false
    this.saving = false
    this.clean = JSON.stringify(this.draft())
    this.onBeforeUnload = (event) => {
      if (!this.isDirty()) return
      event.preventDefault()
      event.returnValue = ""
    }
    this.onBeforeVisit = (event) => {
      if (this.isDirty() && !window.confirm(LEAVE_QUESTION)) event.preventDefault()
    }
    window.addEventListener("beforeunload", this.onBeforeUnload)
    document.addEventListener("turbo:before-visit", this.onBeforeVisit)
    window.Turbo?.cache?.exemptPageFromCache?.()
  }

  disconnect() {
    this.sortable?.destroy()
    clearTimeout(this.yamlTimer)
    window.removeEventListener("beforeunload", this.onBeforeUnload)
    document.removeEventListener("turbo:before-visit", this.onBeforeVisit)
  }

  // --- leaving -------------------------------------------------------------------------------------

  isDirty() {
    return !this.leaving && JSON.stringify(this.draft()) !== this.clean
  }

  // Reset's form, once its own confirm is answered (`turbo:submit-start` fires after it): the draft
  // is being thrown away on purpose, so the visit Reset's redirect proposes must not ask again.
  discard() {
    this.leaving = true
  }

  // …and if that request failed, the draft is still here and still worth asking about.
  resumeGuard(event) {
    if (!event.detail?.success) this.leaving = false
  }

  // --- the draft, read off the slots ---------------------------------------------------------

  draft() {
    const d = { layout: 1, panels: this.slotTargets.map((slot) => this.entry(slot)) }
    // The page intro is rendered in edit mode only, and a draft with no `page` mapping leaves the
    // cover exactly as it is (Project::LayoutDocument#page_from answers nil).
    if (this.hasPageTarget) {
      d.page = { cover: this.pageTarget.dataset.cover || null }
    }
    return d
  }

  entry(slot) {
    const d = slot.dataset
    // A TAB'S ENTRY IS THREE FIELDS AND IS BUILT BEFORE `hidden`/`width` ARE EVEN NAMED (2026-09-09,
    // tabs; spec decision 5). Not tidiness: Project::LayoutDocument refuses a tab entry carrying any
    // other attribute, so a draft that emitted `hidden: false` on a separator made Save answer "a
    // tab takes only a name (“hidden” is not allowed)" for every tabbed project.
    if (d.kind === "tab") return { key: d.key, kind: "tab", name: (d.name || "").trim() }
    const e = { key: d.key, hidden: d.hidden === "true", width: d.width }
    if (d.view) e.view = d.view
    if (d.title) e.title = d.title
    if (d.intro) e.intro = d.intro
    return e
  }

  slotOf(event) {
    return event.currentTarget.closest(".panel-slot")
  }

  changed() {
    this.countTabs()
    this.refreshYaml()
  }

  // --- order -----------------------------------------------------------------------------------

  up(event) { this.step(this.slotOf(event), -1) }
  down(event) { this.step(this.slotOf(event), 1) }

  step(slot, delta) {
    const movable = this.slotTargets
    const i = movable.indexOf(slot)
    const j = i + delta
    if (i < 0 || j < 0 || j >= movable.length) return
    if (delta < 0) movable[j].before(slot)
    else movable[j].after(slot)
    slot.querySelector(delta < 0 ? "[data-action='layout-editor#up']" : "[data-action='layout-editor#down']")?.focus()
    this.changed()
  }

  // --- hidden ------------------------------------------------------------------------------------

  toggleHidden(event) {
    const slot = this.slotOf(event)
    this.setHidden(slot, slot.dataset.hidden !== "true")
    this.changed()
  }

  setHidden(slot, hidden) {
    slot.dataset.hidden = String(hidden)
    slot.classList.toggle("panel-slot--hidden", hidden)
    const eye = slot.querySelector("[data-layout-editor-target=eye]")
    if (eye) eye.textContent = hidden ? "Show" : "Hide"
  }

  // --- width -------------------------------------------------------------------------------------

  width(event) {
    this.setWidth(this.slotOf(event), event.currentTarget.dataset.width)
    this.changed()
  }

  setWidth(slot, width) {
    slot.dataset.width = width
    slot.classList.toggle("panel--full", width === "full")
    slot.classList.toggle("panel--half", width === "half")
    this.activate(slot, "[data-width]", (b) => b.dataset.width === width)
  }

  // --- view --------------------------------------------------------------------------------------

  async view(event) {
    await this.setView(this.slotOf(event), event.currentTarget.dataset.view)
    this.changed()
  }

  // THE DRAFT KEEPS THE CHOSEN VIEW WHATEVER THE PREVIEW DOES: a failed fetch leaves the old body
  // on screen and says so, and Save still writes the view the maker asked for (spec §6).
  async setView(slot, view) {
    if (slot.dataset.view === view) return
    slot.dataset.view = view
    this.activate(slot, "[data-view]", (b) => b.dataset.view === view)
    const url = new URL(this.panelUrlValue, window.location.origin)
    url.searchParams.set("panel", slot.dataset.key)
    url.searchParams.set("view", view)
    try {
      const res = await fetch(url, { credentials: "same-origin", headers: { Accept: "text/html" } })
      if (!res.ok) throw new Error(`HTTP ${res.status}`)
      slot.querySelector("[data-layout-editor-target=body]").innerHTML = await res.text()
      this.applyTitle(slot, slot.dataset.title || "")
      this.applyIntro(slot, slot.dataset.intro || "")
    } catch (_e) {
      this.toast("The preview for that view did not load. The view is kept and applies on Save.", "alert")
    }
  }

  // --- title and intro -------------------------------------------------------------------------

  title(event) {
    const slot = this.slotOf(event)
    slot.dataset.title = event.currentTarget.value.trim()
    this.applyTitle(slot, slot.dataset.title)
    this.changed()
  }

  intro(event) {
    const slot = this.slotOf(event)
    slot.dataset.intro = event.currentTarget.value.trim()
    this.applyIntro(slot, slot.dataset.intro)
    this.changed()
  }

  applyTitle(slot, title) {
    const input = slot.querySelector(".panel-strip-popover input[data-action='input->layout-editor#title']")
    if (input && input.value.trim() !== title) input.value = title
    const name = title || input?.placeholder || slot.dataset.key
    const label = slot.querySelector("[data-layout-editor-target=name]")
    if (label) label.textContent = name
    const h2 = slot.querySelector(".panel-slot-body .panel h2")
    if (h2) h2.textContent = name
  }

  applyIntro(slot, intro) {
    const input = slot.querySelector(".panel-strip-popover input[data-action='input->layout-editor#intro']")
    if (input && input.value.trim() !== intro) input.value = intro
    const body = slot.querySelector(".panel-slot-body")
    let p = body?.querySelector(".panel-intro")
    if (!p && intro && body) {
      p = document.createElement("p")
      p.className = "panel-intro muted"
      const head = body.querySelector(".panel-head") || body.querySelector(".panel h2")
      head?.after(p)
    }
    if (p) {
      p.textContent = intro
      p.hidden = !intro
    }
  }

  // --- tabs ------------------------------------------------------------------------------------

  // ADD LANDS THE TAB LAST: a separator takes everything BELOW it, so a new one at the top would
  // swallow the whole page into one tab, and a maker who wanted that would still have to drag every
  // panel back out. At the bottom it starts empty, which is what the hint says.
  addTab() {
    if (this.slotTargets.filter((s) => s.dataset.kind === "tab").length >= this.tabCapValue) {
      // SAID, NOT SWALLOWED: the bar's `disabled` reflects the SAVED count, so a tab added within
      // this session reaches this lock with the button still live.
      this.toast(`This page has ${this.tabCapValue} tabs, the most it can hold.`, "alert")
      return
    }

    // THE COUNTER TAKES THE HIGHEST KEY ON THE PAGE INTO ACCOUNT EVERY TIME, not only on the first
    // add: an Apply mints its own `tab:new-N` keys from the server, so a counter that only ever
    // counted its own adds would hand the next one a key already on the page — two slots with one
    // key, which Save refuses as a repeat.
    this.newCounter = Math.max(this.newCounter || 0, this.highestNew()) + 1
    const slot = this.mintSlot(`tab:new-${this.newCounter}`)
    if (!slot) return

    this.gridTarget.appendChild(slot)
    slot.querySelector("input")?.focus()
    this.changed()
  }

  // One empty tab slot, cloned from the server's own template with the placeholder key substituted.
  // Returns null when no template is on the page (read mode has none).
  mintSlot(key) {
    if (!this.hasTabTemplateTarget) return null

    const wrapper = document.createElement("div")
    wrapper.innerHTML = this.tabTemplateTarget.innerHTML.trim().replaceAll(TEMPLATE_KEY, key)
    return wrapper.firstElementChild
  }

  highestNew() {
    return Math.max(0, ...this.slotTargets.map((s) => Number((s.dataset.key.match(NEW_KEY) || [])[1] || 0)))
  }

  tabName(event) {
    this.slotOf(event).dataset.name = event.currentTarget.value.trim()
    this.changed()
  }

  // A DRAFT EDIT, NOT A WRITE: the separator goes and its panels join the group above; Cancel (a
  // reload) brings the tab back and only Save makes the removal final. ASKED FIRST, unless the tab
  // is a nameless empty separator, and the question says
  // what happens to the panels — they are not deleted, which "delete the tab" alone leaves open.
  deleteTab(event) {
    const slot = this.slotOf(event)
    const name = (slot.dataset.name || "").trim()
    const n = this.panelsUnder(slot)
    if (name || n) {
      const what = name ? `the tab “${name}”` : "this tab"
      const rest = n ? ` Its ${n} panel${n === 1 ? "" : "s"} stay on the page and join the panels above it.` : ""
      if (!window.confirm(`Delete ${what}?${rest}`)) return
    }
    slot.remove()
    this.changed()
  }

  // The slots between this separator and the next, or the end, hidden ones included — a hidden
  // panel is still in the tab.
  panelsUnder(tab) {
    const slots = this.slotTargets
    let n = 0
    for (let j = slots.indexOf(tab) + 1; j < slots.length && slots[j].dataset.kind !== "tab"; j++) n++
    return n
  }

  // "3 panels" / "1 panel" / "empty" under each separator.
  countTabs() {
    this.slotTargets.forEach((slot) => {
      if (slot.dataset.kind !== "tab") return
      const n = this.panelsUnder(slot)
      const hint = slot.querySelector("[data-layout-editor-target=tabCount]")
      if (hint) hint.textContent = n ? `${n} panel${n === 1 ? "" : "s"}` : "empty: move panels under it"
    })
  }

  // --- the page intro ------------------------------------------------------------------------------

  pickCover(event) {
    this.setCover(event.currentTarget.dataset.nodeId, event.currentTarget.title)
    this.changed()
  }

  // REMOVE COVER CLEARS THE CHOICE, NOT THE PICTURE (the UX audit's C6): with no cover chosen the
  // page picks one from the project's files (Project#cover_node_id), so after Save the hero
  // is the automatic pick, not empty. The card says that rather than "No cover", which was false
  // the moment the maker saved.
  removeCover() {
    this.setCover("", AUTOMATIC_COVER)
    this.changed()
  }

  setCover(nodeId, name) {
    this.pageTarget.dataset.cover = nodeId
    this.pageTarget.querySelectorAll(".cover-pick").forEach((b) => b.classList.toggle("active", b.dataset.nodeId === nodeId))
    if (this.hasCoverNameTarget) this.coverNameTarget.textContent = name
  }

  // --- the drawer --------------------------------------------------------------------------------

  toggleDrawer(event) {
    const open = this.drawerTarget.hidden
    this.drawerTarget.hidden = !open
    event.currentTarget.setAttribute("aria-expanded", String(open))
    this.element.classList.toggle("layout-editor--drawer", open)
    if (open) this.refreshYaml(true)
    else clearTimeout(this.yamlTimer)
  }

  // Copy follows what is ON SCREEN: hand-typed text updates the copy value too, so a paste with an
  // error that Apply refused still copies as typed (found in review).
  yamlTyped(event) {
    this.copyTarget.dataset.copyTextValue = event.currentTarget.value
  }

  refreshYaml(now = false) {
    clearTimeout(this.yamlTimer)
    if (this.drawerTarget.hidden) return
    this.yamlTimer = setTimeout(() => this.fetchYaml(), now ? 0 : YAML_DEBOUNCE_MS)
  }

  async fetchYaml() {
    try {
      const res = await this.post(this.yamlUrlValue, { draft: this.draft() })
      const text = await res.text()
      this.yamlTarget.value = text
      this.copyTarget.dataset.copyTextValue = text
    } catch (_e) {
      this.note(["The text view could not be refreshed."], [])
    }
  }

  async apply() {
    let data
    try {
      // The draft rides beside the text so the server merges into what is ON SCREEN, not the row.
      const res = await this.post(this.parseUrlValue, { yaml: this.yamlTarget.value, draft: this.draft() })
      data = await res.json()
    } catch (_e) {
      this.note(["Apply failed: the server did not answer."], [])
      return
    }
    this.note(data.errors, data.notes)
    if (data.errors.length) return
    await this.adopt(data.draft)
  }

  // Re-append the slots in the draft's order (a slot the draft does not name — none, the merge is
  // total — would stay where it is), then apply every attribute, fetching bodies for changed views.
  async adopt(draft) {
    const byKey = new Map(this.slotTargets.map((s) => [s.dataset.key, s]))
    for (const e of draft.panels) {
      let slot = byKey.get(e.key)
      // A TAB ENTRY WITH NO SLOT IS ONE THE PASTED TEXT CREATED: Project::LayoutDocument mints
      // `tab:new-N` for a `tab:` entry that matches no tab here, so Apply has to be able to put a
      // tab on the page that was not there a moment ago — the same slot Add mints.
      if (!slot && e.kind === "tab") {
        slot = this.mintSlot(e.key)
        if (slot) byKey.set(e.key, slot)
      }
      if (!slot) continue

      // A TAB IS PLACED AND RENAMED AND NOTHING ELSE (2026-09-09, tabs): `setHidden`/`setWidth`
      // below would write `data-hidden`/`data-width` onto a separator, which `entry()` no longer
      // reads but the YAML drawer's next refresh would have to explain away.
      if (e.kind === "tab") {
        this.gridTarget.appendChild(slot)
        slot.dataset.name = e.name || ""
        const input = slot.querySelector("input.tab-name")
        if (input) input.value = slot.dataset.name
        continue
      }

      this.gridTarget.appendChild(slot)
      this.setHidden(slot, Boolean(e.hidden))
      this.setWidth(slot, e.width)
      slot.dataset.title = e.title || ""
      slot.dataset.intro = e.intro || ""
      this.applyTitle(slot, slot.dataset.title)
      this.applyIntro(slot, slot.dataset.intro)
      if (e.view) await this.setView(slot, e.view)
    }
    if (this.hasPageTarget && draft.page) this.adoptPage(draft.page)
    this.countTabs()
    this.refreshYaml(true)
  }

  adoptPage(page) {
    const cover = page.cover || ""
    const picked = cover ? this.pageTarget.querySelector(`.cover-pick[data-node-id="${cover}"]`) : null
    // A COVER FROM OUTSIDE THE FOLDER HAS NO BUTTON HERE AND NO NAME TO READ (spec §3): it keeps
    // working and the card keeps saying what it already said, rather than inventing a name.
    const current = this.hasCoverNameTarget ? this.coverNameTarget.textContent : ""
    this.setCover(cover, cover ? (picked ? picked.title : current) : AUTOMATIC_COVER)
  }

  note(errors, notes) {
    this.notesTarget.replaceChildren()
    const add = (text, cls) => {
      const p = document.createElement("p")
      p.className = cls
      p.textContent = text
      this.notesTarget.appendChild(p)
    }
    errors.forEach((e) => add(e, "layout-note layout-note--error"))
    notes.forEach((n) => add(n, "layout-note"))
    if (!errors.length && !notes.length) add("Valid.", "layout-note layout-note--ok")
  }

  // --- Save ----------------------------------------------------------------------------------------

  // WHAT SAVE REFUSES TO POST (found in review): a blank or duplicate tab name makes the server
  // refuse the whole draft. That refusal no longer costs the session anything (`submit` keeps the
  // draft on a refusal), but asking here first still does what the server cannot: the toast names
  // the tab, the slot is scrolled into view and focused, and no round trip is spent. The duplicate
  // check is case-insensitive because the document's is, and the name is quoted AS TYPED, like the
  // server's own message.
  slotProblem(slot) {
    const d = slot.dataset
    switch (d.kind) {
      case "tab": {
        const name = (d.name || "").trim()
        if (!name) return "a tab needs a name"
        const twin = this.slotTargets.find((s) => s !== slot && s.dataset.kind === "tab" && (s.dataset.name || "").trim().toLowerCase() === name.toLowerCase())
        return twin ? `two tabs are named “${name}”` : null
      }
      default:
        return null
    }
  }

  // THE FORM NEVER SUBMITS ITSELF: the browser's own submit would follow Projects::PanelsController's
  // redirect, which on a refusal reloads the SAVED layout over the draft (the UX audit's B1). Save
  // posts the same form as data instead (`submit`) and stays on this page unless the server agrees.
  save(event) {
    event.preventDefault()
    const problems = this.slotTargets.filter((s) => s.dataset.kind).map((s) => [s, this.slotProblem(s)]).filter(([, p]) => p)
    if (problems.length) {
      const [slot, problem] = problems[0]
      slot.scrollIntoView({ block: "center" })
      slot.querySelector("input, textarea")?.focus()
      this.toast(`Not saved: ${problem}. Fill it in or delete it; nothing else was lost.`, "alert")
      return
    }
    this.draftTarget.value = JSON.stringify(this.draft())
    this.submit(event.submitter)
  }

  // THE FORM'S OWN FIELDS, POSTED AS THEY ARE — the authenticity token, `_method=patch` and the
  // `layout` field just filled — with Accept: application/json, which is the one thing that tells
  // the panels door this is the editor asking. Agreed: the server has set the flash, and the visit
  // goes where it says with the guard stood down. Refused, or no answer: an alert, the Save button
  // back, and every slot exactly as the maker left it.
  async submit(button) {
    if (this.saving) return
    this.saving = true
    if (button) button.disabled = true
    let res = null
    let data = null
    try {
      res = await fetch(this.formTarget.action, {
        method: "POST",
        credentials: "same-origin",
        headers: { Accept: "application/json", "X-CSRF-Token": document.querySelector("meta[name=csrf-token]")?.content ?? "" },
        body: new FormData(this.formTarget)
      })
      data = await res.json()
    } catch (_e) {
      data = null
    }
    if (res?.ok && data?.location) {
      this.leaving = true
      if (window.Turbo) window.Turbo.visit(data.location)
      else window.location.assign(data.location)
      return
    }
    this.saving = false
    if (button) button.disabled = false
    this.toast(data?.error
      ? `${data.error} Your changes are still on this page.`
      : "Not saved: the server did not answer. Your changes are still on this page; try Save again.", "alert")
  }

  // --- helpers -------------------------------------------------------------------------------------

  post(url, body) {
    return fetch(url, {
      method: "POST",
      credentials: "same-origin",
      headers: {
        "Content-Type": "application/json",
        // The two doors answer JSON (Apply) and plain text (the drawer's YAML).
        Accept: "application/json, text/plain",
        "X-CSRF-Token": document.querySelector("meta[name=csrf-token]")?.content ?? ""
      },
      body: JSON.stringify(body)
    }).then((res) => {
      if (!res.ok) throw new Error(`HTTP ${res.status}`)
      return res
    })
  }

  // The look (`active`) and what a screen reader hears (`aria-pressed`) move together, here only.
  activate(slot, selector, chosen) {
    slot.querySelectorAll(`.panel-strip button${selector}`).forEach((b) => {
      b.classList.toggle("active", chosen(b))
      b.setAttribute("aria-pressed", String(chosen(b)))
    })
  }

  // THE SHELL'S OWN TOAST, BUILT THE WAY layouts/_flash.html.erb BUILDS ONE: the same classes, role,
  // `toast` target and close button, so the stack's controller (toast_controller.js) times, pauses
  // and dismisses it like any other — this controller keeps no timer of its own. `kind` is "alert"
  // or "notice" and has no default, so a new message has to say which it is — and one that says
  // nothing FAILS SAFE TO AN ALERT, because a problem drawn as a notice reads "Done". An alert stays
  // until dismissed, as the shell's does, and a notice removes itself. The same text twice is one toast,
  // moved to the end — three refused Saves are one problem, not three.
  toast(text, kind) {
    const stack = document.querySelector(".flash-stack")
    if (!stack) return
    stack.querySelectorAll(".flash[data-layout-editor-toast]").forEach((old) => {
      if (old.querySelector(".flash-text")?.textContent === text) old.remove()
    })
    const alert = kind !== "notice"
    const item = document.createElement("div")
    item.className = `flash ${alert ? "flash-alert" : "flash-notice"}`
    item.setAttribute("role", alert ? "alert" : "status")
    item.dataset.toastTarget = "item"
    item.dataset.layoutEditorToast = ""
    const span = document.createElement("span")
    span.className = "flash-text"
    span.textContent = text
    const close = document.createElement("button")
    close.type = "button"
    close.className = "flash-close"
    close.setAttribute("aria-label", "Dismiss")
    close.title = "Dismiss"
    close.dataset.action = "toast#dismiss"
    close.textContent = "×"
    item.append(span, close)
    stack.appendChild(item)
  }
}
