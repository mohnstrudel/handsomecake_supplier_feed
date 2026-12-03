import { Controller } from "@hotwired/stimulus"

// Shows a UTC <time> element in the viewer's own time zone; the exact UTC
// value stays available in the title attribute.
export default class extends Controller {
  connect() {
    const date = new Date(this.element.getAttribute("datetime"))
    if (Number.isNaN(date.getTime())) return

    this.element.textContent = new Intl.DateTimeFormat(undefined, {
      year: "numeric", month: "short", day: "2-digit", hour: "2-digit", minute: "2-digit"
    }).format(date)
  }
}
