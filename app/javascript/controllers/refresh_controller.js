import { Controller } from "@hotwired/stimulus"

// Reloads the current page (as a Turbo visit) while a background job is in
// progress, and leaves the person where they are: the scroll position, the
// open folds and the focus with its caret are taken from the page right
// before it is replaced and given to the new one. The server stops rendering
// this controller once the page is no longer busy.
//
// It never takes away what a person has at hand (held): a changed form
// (changes_controller.js marks it data-changed, and a form it does not watch
// marks itself with input->refresh#changed), any other field that was typed
// in or chosen from and still differs from what the server wrote, an open
// list of a searchable field, the open large view. It then looks again after
// its interval. Who begins to type while the new page is on its way keeps
// the old one, too: that answer is not shown.
const FOCUSABLE = "a[href], button, input, select, textarea, summary"

export default class extends Controller {
  static values = { interval: { type: Number, default: 5000 } }

  connect() {
    this.edited = new Set()
    this.editing = (event) => this.edited.add(event.target)
    this.rendering = (event) => this.beforeRender(event)
    this.loaded = () => this.restore()
    this.left = () => this.finish()
    document.addEventListener("input", this.editing)
    document.addEventListener("change", this.editing)
    this.written = this.openFolds()
    this.schedule()
  }

  disconnect() {
    clearTimeout(this.timer)
    document.removeEventListener("input", this.editing)
    document.removeEventListener("change", this.editing)
  }

  schedule() {
    clearTimeout(this.timer)
    this.timer = setTimeout(() => this.reload(), this.intervalValue)
  }

  // Marks the form of the field that was typed in or chosen from.
  changed(event) {
    event.target.form?.setAttribute("data-changed", "")
  }

  reload() {
    if (this.held()) return this.schedule()

    this.finish()
    window.Turbo.visit(window.location.href, { action: "replace", refresh: { scroll: "preserve" } })
    // After the visit has begun, so that only another one ends the watch.
    document.addEventListener("turbo:before-render", this.rendering)
    document.addEventListener("turbo:load", this.loaded)
    document.addEventListener("turbo:visit", this.left)
    document.addEventListener("turbo:submit-start", this.left)
  }

  // Another visit or a submit took the reload's place, or the reload is done.
  finish() {
    document.removeEventListener("turbo:before-render", this.rendering)
    document.removeEventListener("turbo:load", this.loaded)
    document.removeEventListener("turbo:visit", this.left)
    document.removeEventListener("turbo:submit-start", this.left)
    this.place = null
  }

  held() {
    if (document.querySelector("form[data-changed], main dialog[open], [role='combobox'][aria-expanded='true']")) return true

    return Array.from(this.edited).some((field) => field.isConnected && this.differs(field))
  }

  // Whether a field has something else than the server wrote. A searchable
  // field's own text is no value: its select has it.
  differs(field) {
    if (field.getAttribute("role") === "combobox") return false
    if (["checkbox", "radio"].includes(field.type)) return field.checked !== field.defaultChecked
    if (!field.options) return field.value !== field.defaultValue

    const written = Array.from(field.options).findIndex((option) => option.defaultSelected)
    return field.selectedIndex !== Math.max(written, 0)
  }

  beforeRender(event) {
    if (this.held()) {
      // The answer is dropped: this page stays, and looks again later.
      event.detail.render = () => {}
      this.finish()
      return this.schedule()
    }

    const open = this.openFolds()
    this.place = {
      path: window.location.pathname, open, closed: new Set([...this.written].filter((key) => !open.has(key))),
      focus: this.focused(), mark: this.mark()
    }
  }

  restore() {
    const place = this.place
    this.finish()
    if (!place || window.location.pathname !== place.path) return

    this.folds().forEach((fold, key) => {
      if (place.open.has(key)) fold.setAttribute("open", "")
      if (place.closed.has(key)) fold.removeAttribute("open")
    })
    this.refocus(place.focus)
    this.scrollToMark(place.mark)
  }

  // The page's folds by a name the next page has, too: the id, else the
  // nearest id above, the summary's words without numbers, and the how
  // manieth of that name it is.
  folds() {
    const folds = new Map()
    document.querySelectorAll("main details").forEach((fold) => {
      const words = fold.querySelector("summary")?.textContent.replace(/\d+/g, "").replace(/\s+/g, " ").trim()
      const name = fold.id || `${fold.parentElement.closest("[id]")?.id}/${words}`
      let count = 1
      while (folds.has(`${name}/${count}`)) count += 1
      folds.set(`${name}/${count}`, fold)
    })
    return folds
  }

  openFolds() {
    return new Set([...this.folds()].filter(([, fold]) => fold.open).map(([key]) => key))
  }

  // Where the focus is: the element's id, else its place among what can
  // take the focus under the nearest id above, with its words.
  focused() {
    const element = document.activeElement
    if (!element || element === document.body) return null

    const above = element.parentElement?.closest("[id]")
    return {
      id: element.id, above: above?.id, index: above ? Array.from(above.querySelectorAll(FOCUSABLE)).indexOf(element) : -1,
      words: element.textContent, caret: this.caret(element)
    }
  }

  refocus(focus) {
    if (!focus) return

    let element = focus.id ? document.getElementById(focus.id) : null
    if (!focus.id && focus.above) {
      element = document.getElementById(focus.above)?.querySelectorAll(FOCUSABLE)[focus.index]
      if (element?.textContent !== focus.words) return
    }
    if (!element) return

    element.focus({ preventScroll: true })
    if (focus.caret) element.setSelectionRange(...focus.caret)
    // A searchable field opens its list with the focus; it was closed, or the page had not reloaded.
    if (element.getAttribute("role") === "combobox") element.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape" }))
  }

  // Null for a field without a caret, a date or a number.
  caret(element) {
    try { return element.selectionStart == null ? null : [element.selectionStart, element.selectionEnd] } catch { return null }
  }

  // What stands at the top of the window, so that a section that grew above
  // it does not push the page away. At the very top the page stays there.
  mark() {
    if (window.scrollY === 0) return null

    const sections = Array.from(document.querySelectorAll("main section[id], main details[id]"))
    const first = sections.find((section) => section.getBoundingClientRect().bottom > 0)
    return first ? { id: first.id, top: first.getBoundingClientRect().top } : null
  }

  scrollToMark(mark) {
    const section = mark && document.getElementById(mark.id)
    if (section) window.scrollBy(0, section.getBoundingClientRect().top - mark.top)
  }
}
