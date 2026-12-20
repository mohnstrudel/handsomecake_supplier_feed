import { Controller } from "@hotwired/stimulus"

// The unsaved changes of a product's page. It compares the fields of each
// watched form (its own and those that name it with form=) with what the
// page came with, marks a form that differs data-changed, shows the save bar
// and, of the bar's buttons, those of the changed forms. With a changed form
// it asks before the page is left; a submit asks nothing. Everything it
// shows was written by the server.
export default class extends Controller {
  static targets = ["form", "bar", "save"]

  connect() {
    this.initial = new Map(this.formTargets.map((form) => [form, this.snapshot(form)]))
    this.submitting = false
    this.unloading = (event) => this.beforeUnload(event)
    this.visiting = (event) => this.beforeVisit(event)
    window.addEventListener("beforeunload", this.unloading)
    document.addEventListener("turbo:before-visit", this.visiting)
  }

  disconnect() {
    window.removeEventListener("beforeunload", this.unloading)
    document.removeEventListener("turbo:before-visit", this.visiting)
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

  submitted() {
    this.submitting = true
  }

  beforeUnload(event) {
    if (this.submitting || !this.changed()) return

    event.preventDefault()
    event.returnValue = ""
  }

  beforeVisit(event) {
    if (this.submitting || !this.changed()) return
    if (!window.confirm("You have unsaved changes. Leave this page without saving them?")) event.preventDefault()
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
