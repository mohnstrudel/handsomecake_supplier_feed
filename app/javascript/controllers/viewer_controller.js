import { Controller } from "@hotwired/stimulus"

// The large view of the gallery: one modal <dialog> per approved image,
// written by the server, whose picture loads only when it opens. Its
// button opens it; previous and next move among the dialogs, so among
// approved images only; Escape or "Close" close it (showModal keeps the
// focus inside), and the focus goes back to the button it was opened from.
export default class extends Controller {
  static targets = ["opener", "dialog"]

  open(event) {
    const index = this.openerTargets.indexOf(event.currentTarget)
    if (index < 0) return

    this.opener = event.currentTarget
    this.showAt(index)
  }

  previous() {
    this.showAt(this.index - 1)
  }

  next() {
    this.showAt(this.index + 1)
  }

  close() {
    this.dialogTargets.forEach((dialog) => { if (dialog.open) dialog.close() })
  }

  // A dialog closed: unless another one is open now (previous, next), back to the button.
  closed() {
    if (this.dialogTargets.some((dialog) => dialog.open)) return

    this.opener?.focus()
  }

  showAt(index) {
    const dialogs = this.dialogTargets
    if (dialogs.length === 0) return

    this.index = (index + dialogs.length) % dialogs.length
    this.close()
    dialogs[this.index].showModal()
  }
}
