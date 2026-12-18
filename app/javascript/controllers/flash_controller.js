import { Controller } from "@hotwired/stimulus"

// A notice or an alert at the top of a page (admin/shared/_flash). It goes
// when its "Dismiss" button is pressed and not before: no timer hides a
// message, since an alert has to be read.
export default class extends Controller {
  dismiss() {
    this.element.remove()
  }
}
