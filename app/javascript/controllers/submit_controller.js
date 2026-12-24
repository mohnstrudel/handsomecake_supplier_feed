import { Controller } from "@hotwired/stimulus"

// On <body>: a form that changes something is sent once. While it is being
// sent it carries data-sending, which the stylesheet shows on its buttons
// (components/base.css), and a second submit of the same form is refused. Turbo
// disables the pressed button of the forms it sends; this also covers Enter
// in a field, and the forms sent without Turbo.
//
// It changes nothing a form sends. A form that only reads (method "get": the
// filters, which are sent again while someone types) is left alone. That is
// why the mark is the controller's own and not aria-busy: Turbo sets
// aria-busy on every form it sends, the filters included.
//
// A form Turbo sends ("turbo") is released when Turbo says it is done. A form
// the browser sends itself ("browser") ends with a new page; where the answer
// is no new page (a download, a 204) nothing would release it, so three
// things do: LIMIT milliseconds, the page shown again, and the tab coming
// back to the front.
const MARK = "data-sending"
const LIMIT = 10000

export default class extends Controller {
  connect() {
    this.timers = new Map()
  }

  disconnect() {
    this.reset()
  }

  // The browser's submit event, before Turbo or the browser sends the form.
  sent(event) {
    const form = event.target
    if (!this.writes(form, event.submitter)) return

    if (form.hasAttribute(MARK)) {
      event.preventDefault()
      event.stopPropagation()
    } else if (form.closest('[data-turbo="false"]')) {
      form.setAttribute(MARK, "browser")
      this.timers.set(form, setTimeout(() => this.release(form), LIMIT))
    }
  }

  // Turbo starts to send a form: after its confirmation, if it has one.
  busy(event) {
    const form = event.target
    if (this.writes(form, event.detail.formSubmission.submitter)) form.setAttribute(MARK, "turbo")
  }

  done(event) {
    this.release(event.target)
  }

  // A page shown again from the browser's own cache: nothing is being sent.
  reset() {
    this.element.querySelectorAll(`form[${MARK}]`).forEach((form) => this.release(form))
  }

  // The tab is in front again. What the browser was sending has been answered
  // without a new page, or this page would be gone.
  returned() {
    if (document.visibilityState !== "visible") return

    this.element.querySelectorAll(`form[${MARK}="browser"]`).forEach((form) => this.release(form))
  }

  release(form) {
    clearTimeout(this.timers.get(form))
    this.timers.delete(form)
    form.removeAttribute(MARK)
  }

  writes(form, submitter) {
    if (!(form instanceof HTMLFormElement)) return false

    const method = (submitter && submitter.getAttribute("formmethod")) || form.getAttribute("method") || "get"
    return method.toLowerCase() !== "get"
  }
}
