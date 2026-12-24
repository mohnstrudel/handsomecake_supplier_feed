import { Controller } from "@hotwired/stimulus"

// The menu "More" of a product's page, a <details>: Escape closes it and
// gives the focus back to its button, a click outside closes it.
export default class extends Controller {
  static targets = ["button", "panel"]

  // The key is spent on what it closed: with the profile open in the drawer,
  // the first Escape closes the profile and the next one the drawer.
  close(event) {
    if (!this.element.hasAttribute("open")) return

    event.stopPropagation()
    this.element.removeAttribute("open")
    this.buttonTarget.focus()
  }

  // For a panel that lies over the page: the keyboard went on, so the panel
  // must not cover where it went. The focus stays there. Nothing is closed
  // where the focus went nowhere (a select's own list, another window), nor
  // where the panel stands in the page: it covers nothing then, and closing
  // it would move what a finger is about to press.
  left(event) {
    const to = event.relatedTarget
    if (!to || this.element.contains(to)) return
    if (this.hasPanelTarget && getComputedStyle(this.panelTarget).position === "absolute") this.element.removeAttribute("open")
  }

  outside(event) {
    if (this.element.hasAttribute("open") && !this.element.contains(event.target)) this.element.removeAttribute("open")
  }
}
