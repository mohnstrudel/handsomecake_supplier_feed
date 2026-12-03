import { Controller } from "@hotwired/stimulus"

// Submits a filter form as the user types (debounced) or changes a select.
export default class extends Controller {
  static values = { delay: { type: Number, default: 300 } }

  disconnect() {
    clearTimeout(this.timeout)
  }

  now() {
    clearTimeout(this.timeout)
    this.element.requestSubmit()
  }

  later() {
    clearTimeout(this.timeout)
    this.timeout = setTimeout(() => this.element.requestSubmit(), this.delayValue)
  }
}
