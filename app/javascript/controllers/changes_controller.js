import { Controller } from "@hotwired/stimulus"

// The unsaved changes of a product's page. It compares the fields of each
// watched form (its own and those that name it with form=) with what the
// page came with, marks a form that differs data-changed, shows the save bar
// and, of the bar's buttons, those of the changed forms. With a changed form
// it asks before the page is left: by a link, by a reload, and by a submit
// of any other form of the page, whose answer replaces the page (a decision,
// an unlock, a run). A submit of a watched form asks nothing. The visit
// that follows a submit asks nothing once its request was sent (Turbo's own
// question, "Approve this image…?", may still cancel it before), and asks
// again where the request failed. Everything it shows was written by the
// server.
const QUESTION = "You have unsaved changes. Leave this page without saving them?"

export default class extends Controller {
  static targets = ["form", "bar", "save"]

  connect() {
    this.initial = new Map(this.formTargets.map((form) => [form, this.snapshot(form)]))
    this.submitting = false
    this.unloading = (event) => this.beforeUnload(event)
    this.visiting = (event) => this.beforeVisit(event)
    this.sending = (event) => this.beforeSubmit(event)
    this.starting = () => this.submitStarted()
    this.ending = (event) => this.submitEnded(event)
    window.addEventListener("beforeunload", this.unloading)
    document.addEventListener("turbo:before-visit", this.visiting)
    // In the capture phase, before Turbo takes the submit: a "no" leaves the form unsent.
    document.addEventListener("submit", this.sending, true)
    document.addEventListener("turbo:submit-start", this.starting)
    document.addEventListener("turbo:submit-end", this.ending)
  }

  disconnect() {
    window.removeEventListener("beforeunload", this.unloading)
    document.removeEventListener("turbo:before-visit", this.visiting)
    document.removeEventListener("submit", this.sending, true)
    document.removeEventListener("turbo:submit-start", this.starting)
    document.removeEventListener("turbo:submit-end", this.ending)
  }

  check() {
    let any = false
    this.formTargets.forEach((form) => {
      const changed = this.initial.has(form) && this.snapshot(form) !== this.initial.get(form)
      form.toggleAttribute("data-changed", changed)
      any = any || changed
    })
    this.barTarget.toggleAttribute("hidden", !any)
    this.saveTargets.forEach((button) => button.toggleAttribute("hidden", !button.form?.hasAttribute("data-changed")))
  }

  beforeSubmit(event) {
    if (this.formTargets.includes(event.target) || !this.changed()) return
    if (!window.confirm(QUESTION)) event.preventDefault()
  }

  submitStarted() {
    this.submitting = true
  }

  submitEnded(event) {
    if (!event.detail.success) this.submitting = false
  }

  beforeUnload(event) {
    if (this.submitting || !this.changed()) return

    event.preventDefault()
    event.returnValue = ""
  }

  beforeVisit(event) {
    if (this.submitting || !this.changed()) return
    if (!window.confirm(QUESTION)) event.preventDefault()
  }

  changed() {
    return this.formTargets.some((form) => form.hasAttribute("data-changed"))
  }

  // The names and values of a form's fields; a button is no value.
  snapshot(form) {
    const fields = Array.from(form.elements).filter((field) => field.name && !["submit", "button", "reset"].includes(field.type))
    return JSON.stringify(fields.map((field) => [field.name, ["checkbox", "radio"].includes(field.type) ? field.checked : field.value]))
  }
}
