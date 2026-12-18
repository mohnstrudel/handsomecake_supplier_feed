import { Controller } from "@hotwired/stimulus"

// Shows a UTC <time> element in the viewer's own time zone; the exact UTC
// value stays available in the title attribute. The zone is the viewer's, the
// wording is not: the admin interface is in English (<html lang="en">), and a
// day the server writes reads the same way (Admin::UiHelper::DAY). "en-GB"
// gives "03 Dec 2026, 19:47", with the 24 hours of the UTC text it replaces.
export default class extends Controller {
  connect() {
    const date = new Date(this.element.getAttribute("datetime"))
    if (Number.isNaN(date.getTime())) return

    this.element.textContent = new Intl.DateTimeFormat("en-GB", {
      year: "numeric", month: "short", day: "2-digit", hour: "2-digit", minute: "2-digit"
    }).format(date)
  }
}
