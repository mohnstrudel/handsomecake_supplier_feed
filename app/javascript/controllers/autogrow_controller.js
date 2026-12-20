import { Controller } from "@hotwired/stimulus"

// A text area that grows with its text: the text is copied into the
// wrapper's data-value, and the stylesheet sizes the area by a hidden copy
// of the same box (.field-grow). No size is set here.
export default class extends Controller {
  static targets = ["area"]

  connect() {
    this.copy()
  }

  copy() {
    this.element.setAttribute("data-value", this.areaTarget.value)
  }
}
