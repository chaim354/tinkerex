import { Controller } from "@hotwired/stimulus"

// THE PROJECT PANELS ON THE FOUR PLACES (3D models, Laser, CNC, Design; 2026-12-08) — files/_project_groups.
// Each panel is a <details>, so it folds without this script; what this adds is MEMORY and the
// Expand all / Collapse all bar. A fold is written to the place's own cookie (`groups_closed_<scope>`,
// named by the server in `cookieValue`) and the server draws a folded panel closed on the next visit
// (ProjectGroupsHelper), the shell's rule for remembered state: the theme and rail cookies are
// written the same way, path=/, a year, samesite=lax, and never read back by a pre-paint script.
//
// THE COOKIE IS READ BEFORE IT IS WRITTEN, never rebuilt from the panels on the page: a search or a
// type chip shows only some of the projects, and a cookie rebuilt from those would forget every fold
// the page is not showing. Each `toggle` (which does not bubble, so the action sits on the panel)
// adds or removes that one panel's key.
const MAX_KEYS = 200 // ProjectGroupsHelper::CLOSED_MAX
const KEY = /^(?:\d{1,12}|none)$/ // ProjectGroupsHelper::CLOSED_KEY

export default class extends Controller {
  static targets = ["bar", "panel"]
  static values = { cookie: String }

  connect() {
    if (this.hasBarTarget) this.barTarget.hidden = false
  }

  remember(event) {
    const panel = event.currentTarget
    const key = panel.dataset.groupKey || ""
    if (!KEY.test(key)) return
    const closed = this.read().filter((k) => k !== key)
    if (!panel.open) closed.push(key)
    this.write(closed)
  }

  expandAll() { this.setAll(true) }

  collapseAll() { this.setAll(false) }

  // THE COOKIE IS WRITTEN HERE, BEFORE THE PANELS MOVE, not left to their `toggle` events: those are
  // queued, so a click on a link straight after Collapse all could leave the page before any of them
  // ran (measured: the system test's next visit found every panel open). The toggles that follow
  // write the same answer again. Only the panels on this page change; folds it is not showing stay.
  setAll(open) {
    const keys = this.panelTargets.map((panel) => panel.dataset.groupKey).filter((k) => KEY.test(k || ""))
    const others = this.read().filter((k) => !keys.includes(k))
    this.write(open ? others : others.concat(keys))
    this.panelTargets.forEach((panel) => { panel.open = open })
  }

  read() {
    const prefix = `${this.cookieValue}=`
    const entry = document.cookie.split("; ").find((c) => c.startsWith(prefix))
    return entry ? entry.slice(prefix.length).split(".").filter((k) => KEY.test(k)) : []
  }

  // The newest folds are kept when the bound is reached, so the panel just folded always is.
  write(keys) {
    const kept = [...new Set(keys)].slice(-MAX_KEYS)
    document.cookie = `${this.cookieValue}=${kept.join(".")}; path=/; max-age=31536000; samesite=lax`
  }
}
