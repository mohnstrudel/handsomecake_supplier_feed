import { Controller } from "@hotwired/stimulus"

// The menu "More" of a product's page, a <details>: Escape closes it and
// gives the focus back to its button, a click outside closes it.
export default class extends Controller {
  static targets = ["button"]

  close() {
    if (!this.element.hasAttribute("open")) return

    this.element.removeAttribute("open")
    this.buttonTarget.focus()
  }

  outside(event) {
    if (this.element.hasAttribute("open") && !this.element.contains(event.target)) this.element.removeAttribute("open")
  }
}
