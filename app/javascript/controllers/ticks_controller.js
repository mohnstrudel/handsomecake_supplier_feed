import { Controller } from "@hotwired/stimulus"

// "Tick all on this page" over a list of checkboxes: the box ticks or
// unticks the others and shows what they are. The button that saves says
// how many are ticked. Without the script the box stays hidden and each row
// is ticked by hand. A row with something to check first (alone) is counted
// and never ticked by "Tick all".
export default class extends Controller {
  static targets = ["toggle", "all", "one", "alone", "count"]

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
    const alone = this.aloneTargets.filter((box) => box.checked).length
    if (this.hasCountTarget) this.countTarget.textContent = `${ticked + alone} of ${this.oneTargets.length + this.aloneTargets.length} ticked`
  }
}
