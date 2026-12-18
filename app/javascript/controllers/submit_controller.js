import { Controller } from "@hotwired/stimulus"

// On <body>: a form that changes something is sent once. While it is being
// sent it carries aria-busy="true", which the stylesheet shows on its buttons
// (components.css), and a second submit of the same form is refused. Turbo
// disables the pressed button of the forms it sends; this also covers Enter
// in a field, and the forms sent without Turbo.
//
// It changes nothing a form sends. A form that only reads (method "get": the
// filters, which are sent again while someone types) is left alone.
export default class extends Controller {
  // The browser's submit event, before Turbo or the browser sends the form.
  sent(event) {
    const form = event.target
    if (!this.writes(form, event.submitter)) return

    if (this.isBusy(form)) {
      event.preventDefault()
      event.stopPropagation()
    } else if (form.closest('[data-turbo="false"]')) {
      // Sent by the browser itself: no Turbo event follows.
      form.setAttribute("aria-busy", "true")
    }
  }

  // Turbo starts to send a form: after its confirmation, if it has one.
  busy(event) {
    const form = event.target
    if (this.writes(form, event.detail.formSubmission.submitter)) form.setAttribute("aria-busy", "true")
  }

  done(event) {
    event.target.removeAttribute("aria-busy")
  }

  // A page shown again from the browser's own cache: nothing is being sent.
  reset() {
    this.element.querySelectorAll('form[aria-busy="true"]').forEach((form) => form.removeAttribute("aria-busy"))
  }

  isBusy(form) {
    return form.getAttribute("aria-busy") === "true"
  }

  writes(form, submitter) {
    if (!(form instanceof HTMLFormElement)) return false

    const method = (submitter && submitter.getAttribute("formmethod")) || form.getAttribute("method") || "get"
    return method.toLowerCase() !== "get"
  }
}
