import { Controller } from "@hotwired/stimulus"

// Submits a filter form as the user types (debounced) or changes a select.
//
// The lists' forms stand outside the frame they load (#77, PR 3), so the
// number beside "More filters" is not drawn again when a field of it applies.
// Before each submit the controller counts the fields of "More filters" that
// hold a value (the field targets) and writes that number as text into the
// count target: the same words the server writes, " (2 set)", or nothing.
// It writes text only: no markup, no style.
export default class extends Controller {
  static targets = ["field", "count"]
  static values = { delay: { type: Number, default: 300 } }

  disconnect() {
    clearTimeout(this.timeout)
  }

  now() {
    clearTimeout(this.timeout)
    this.recount()
    this.element.requestSubmit()
  }

  later() {
    clearTimeout(this.timeout)
    this.timeout = setTimeout(() => {
      this.recount()
      this.element.requestSubmit()
    }, this.delayValue)
  }

  recount() {
    if (!this.hasCountTarget) return

    const set = this.fieldTargets.filter((field) => field.value.trim() !== "").length
    this.countTarget.textContent = set > 0 ? ` (${set} set)` : ""
  }
}
