import { Controller } from "@hotwired/stimulus"

// Copies a text the server wrote (a product's key) to the clipboard, and
// shows the word the server wrote beside it ("Copied") inside a live region,
// so that a screen reader says it too. The button stays hidden where the
// browser offers no clipboard.
export default class extends Controller {
  static targets = ["button", "done"]
  static values = { text: String }

  connect() {
    if (navigator.clipboard) this.buttonTarget.removeAttribute("hidden")
  }

  disconnect() {
    clearTimeout(this.timer)
  }

  async copy() {
    try {
      await navigator.clipboard.writeText(this.textValue)
    } catch {
      return
    }
    this.doneTarget.removeAttribute("hidden")
    clearTimeout(this.timer)
    this.timer = setTimeout(() => this.doneTarget.setAttribute("hidden", ""), 2000)
  }
}
