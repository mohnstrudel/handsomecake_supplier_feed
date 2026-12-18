import { Controller } from "@hotwired/stimulus"

// The readout under the dashboard's cost chart (admin/dashboard/_cost_chart).
// The server drew the chart and worded every day; this shows the sentence of
// the day the pointer or the keyboard is on, and moves the keyboard from day
// to day. It formats no number and asks no server. Without it the chart, the
// title of each bar and the table under it are all there.
export default class extends Controller {
  static targets = ["day", "readout"]

  connect() {
    this.standard = this.readoutTarget.textContent
  }

  show(event) {
    this.readoutTarget.textContent = event.currentTarget.getAttribute("data-chart-text")
  }

  reset() {
    this.readoutTarget.textContent = this.standard
  }

  // One stop for the Tab key: the arrows, Home and End move among the days.
  move(event) {
    const days = this.dayTargets
    const at = days.indexOf(event.currentTarget)
    const to = { ArrowLeft: at - 1, ArrowRight: at + 1, Home: 0, End: days.length - 1 }[event.key]
    if (to === undefined) return

    event.preventDefault()
    const next = days[Math.min(Math.max(to, 0), days.length - 1)]
    days.forEach((day) => day.setAttribute("tabindex", day === next ? "0" : "-1"))
    next.focus()
  }
}
