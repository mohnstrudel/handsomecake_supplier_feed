import { Controller } from "@hotwired/stimulus"

// The menu "More" of a product's page, a <details>: Escape closes it and
// gives the focus back to its button, a click outside closes it.
export default class extends Controller {
  static targets = ["button"]

  // The key is spent on what it closed: with the profile open in the drawer,
  // the first Escape closes the profile and the next one the drawer.
  close(event) {
    if (!this.element.hasAttribute("open")) return

    if (event) event.stopPropagation()
    this.element.removeAttribute("open")
    this.buttonTarget.focus()
  }

  outside(event) {
    if (this.element.hasAttribute("open") && !this.element.contains(event.target)) this.element.removeAttribute("open")
  }
}
