import { Controller } from "@hotwired/stimulus"

// Reloads the current page (as a Turbo visit that keeps the scroll position)
// while a background fetch is in progress. The server stops rendering this
// controller once the product is no longer busy. While a person has changed
// a form of the page (changes_controller.js marks it data-changed), it does
// not reload but looks again after its interval: a reload in the background
// must not replace what was typed. A form that changes_controller.js does not
// watch (a list's filters) says so itself, with input->refresh#changed.
export default class extends Controller {
  static values = { interval: { type: Number, default: 5000 } }

  connect() {
    this.schedule()
  }

  disconnect() {
    clearTimeout(this.timer)
  }

  schedule() {
    this.timer = setTimeout(() => this.reload(), this.intervalValue)
  }

  // Marks the form of the field that was typed in or chosen from.
  changed(event) {
    event.target.form?.setAttribute("data-changed", "")
  }

  reload() {
    if (document.querySelector("form[data-changed]")) return this.schedule()

    window.Turbo.visit(window.location.href, { action: "replace" })
  }
}
