import { Controller } from "@hotwired/stimulus"

// Tabs by the ARIA pattern, for the gallery and the descriptions of a
// product's page. Without script every panel is shown and the tabs, which
// the server writes hidden, are not. Once connected it shows the tabs and
// one panel (the hidden attribute on the others), moves between the tabs
// with the arrow keys, Home and End (one tab in the order of the page, the
// chosen one) or with the two step buttons of a panel, and keeps the choice per key in the browser's tab
// (sessionStorage), so that after a decision the page comes back on the
// same image. "Compare with English" keeps the pinned panel beside the
// chosen one. Tabs and panels pair by their order. The server writes the
// panels as what they are without script (a list of images, three
// descriptions one under the other); once the tabs are shown, each panel
// becomes the tab panel of its tab, and a list that holds them (a group
// target) is no list any more.
const STORE = "hsmc:tabs:"

export default class extends Controller {
  static targets = ["tab", "panel", "list", "compare", "pinned", "group"]
  static values = { key: String }

  connect() {
    if (this.tabTargets.length === 0) return

    this.groupTargets.forEach((group) => group.setAttribute("role", "none"))
    this.panelTargets.forEach((panel, position) => {
      panel.setAttribute("role", "tabpanel")
      if (this.tabTargets[position]) panel.setAttribute("aria-labelledby", this.tabTargets[position].id)
    })
    this.compared = false
    const stored = this.remembered()
    const chosen = this.tabTargets.findIndex((tab) => tab.id === stored)
    const preset = this.tabTargets.findIndex((tab) => tab.getAttribute("aria-selected") === "true")
    this.show(chosen >= 0 ? chosen : Math.max(preset, 0))
    this.listTargets.forEach((list) => list.removeAttribute("hidden"))
    this.element.setAttribute("data-tabs-ready", "")
  }

  select(event) {
    const index = this.tabTargets.indexOf(event.currentTarget)
    if (index < 0) return

    this.show(index)
    this.remember(this.tabTargets[index].id)
  }

  key(event) {
    const tabs = this.tabTargets
    const index = tabs.indexOf(event.currentTarget)
    const moves = { ArrowRight: index + 1, ArrowDown: index + 1, ArrowLeft: index - 1, ArrowUp: index - 1, Home: 0, End: tabs.length - 1 }
    if (index < 0 || !(event.key in moves)) return

    event.preventDefault()
    const next = (moves[event.key] + tabs.length) % tabs.length
    this.show(next)
    this.remember(tabs[next].id)
    tabs[next].focus()
  }

  // "Previous image" and "Next image" on a panel (by: -1 or 1): the focus goes
  // to the same button of the panel that is shown now.
  step(event) {
    const by = Number(event.params.by)
    const next = (this.current + by + this.tabTargets.length) % this.tabTargets.length
    this.show(next)
    this.remember(this.tabTargets[next].id)
    this.panelTargets[next]?.querySelector(`[data-tabs-by-param="${by}"]`)?.focus()
  }

  compare() {
    this.compared = !this.compared
    this.compareTargets.forEach((button) => button.setAttribute("aria-pressed", String(this.compared)))
    this.element.toggleAttribute("data-compare", this.compared)
    this.show(this.current)
  }

  show(index) {
    this.current = index
    this.tabTargets.forEach((tab, position) => {
      tab.setAttribute("aria-selected", String(position === index))
      tab.setAttribute("tabindex", position === index ? "0" : "-1")
    })
    this.panelTargets.forEach((panel, position) => {
      const shown = position === index || (this.compared && this.pinnedTargets.includes(panel))
      panel.toggleAttribute("hidden", !shown)
    })
  }

  remembered() {
    if (!this.keyValue) return null
    try { return window.sessionStorage.getItem(STORE + this.keyValue) } catch { return null }
  }

  remember(id) {
    if (!this.keyValue) return
    try { window.sessionStorage.setItem(STORE + this.keyValue, id) } catch { }
  }
}
