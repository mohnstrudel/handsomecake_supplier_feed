import { Controller } from "@hotwired/stimulus"

// "Tick all on this page" over a list of checkboxes: the box ticks or
// unticks the others and shows what they are. The button that saves says
// how many are ticked. Without the script the box stays hidden and each row
// is ticked by hand.
export default class extends Controller {
  static targets = ["toggle", "all", "one", "count"]

  connect() {
    if (this.hasToggleTarget) this.toggleTarget.removeAttribute("hidden")
    this.show()
  }

  toggle() {
    this.oneTargets.forEach((box) => { box.checked = this.allTarget.checked })
    this.show()
  }

  show() {
    const ticked = this.oneTargets.filter((box) => box.checked).length
    if (this.hasAllTarget) {
      this.allTarget.checked = ticked > 0 && ticked === this.oneTargets.length
      this.allTarget.indeterminate = ticked > 0 && ticked < this.oneTargets.length
    }
    if (this.hasCountTarget) this.countTarget.textContent = `${ticked} of ${this.oneTargets.length} ticked`
  }
}
