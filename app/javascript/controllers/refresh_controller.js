import { Controller } from "@hotwired/stimulus"

// Reloads the current page (as a Turbo visit that keeps the scroll position)
// while a background fetch is in progress. The server stops rendering this
// controller once the product is no longer busy.
export default class extends Controller {
  static values = { interval: { type: Number, default: 5000 } }

  connect() {
    this.timer = setTimeout(() => {
      window.Turbo.visit(window.location.href, { action: "replace" })
    }, this.intervalValue)
  }

  disconnect() {
    clearTimeout(this.timer)
  }
}
