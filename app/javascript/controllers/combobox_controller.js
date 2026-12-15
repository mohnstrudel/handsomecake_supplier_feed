import { Controller } from "@hotwired/stimulus"

// A plain <select> made searchable (#79): an editable combobox with a list
// that autocompletes, after the ARIA Authoring Practices pattern. On focus
// the list shows every option of the select, whatever the field holds;
// typing filters it anywhere in the name, case and accents ignored. The
// select stays the form control, hidden, so that the request is the same as
// without JavaScript, and text that is no option is never kept: leaving the
// field takes the one entry the typed text names, case and accents ignored
// (so that "deluxe" typed and Save clicked saves Deluxe), and otherwise
// puts the chosen value back. The server checks the value again.
//
// The option the arrows point at is aria-selected and named by the field's
// aria-activedescendant, as the ARIA Authoring Practices have it; the
// variant's current value is marked apart (data-current). "No entry
// matches" is said in a live region.
//
// The markup is cloned from a <template> in the page, so that every class is
// in a file the Tailwind build reads and no HTML is built from strings. The
// list is fixed to the window, so that the scrolling wrapper of a table does
// not cut it off, and placed through properties of its style object: the
// Content Security Policy (style-src 'self') refuses a style attribute in the
// markup, not those (as preview_controller.js does).
//
//   <div data-controller="combobox">
//     <select data-combobox-target="select">…</select>
//     <template data-combobox-target="template">
//       <div data-combobox-part="widget">input, popup with listbox and empty</div>
//       <li data-combobox-part="option"><span data-combobox-part="label"></span></li>
//     </template>
//   </div>
export default class extends Controller {
  static targets = ["select", "template"]

  connect() {
    // A page Turbo restores from its cache was taken with the widget in it.
    this.unbuild()
    const parts = this.templateTarget.content
    this.widget = parts.querySelector("[data-combobox-part='widget']").cloneNode(true)
    this.optionTemplate = parts.querySelector("[data-combobox-part='option']")
    this.input = this.part(this.widget, "input")
    this.popup = this.part(this.widget, "popup")
    this.listbox = this.part(this.widget, "listbox")
    this.empty = this.part(this.widget, "empty")

    this.selectTarget.hidden = true
    this.selectTarget.after(this.widget)
    this.input.value = this.chosen()?.value ?? ""
    this.shown = []
    this.active = -1

    this.listeners = [
      [this.input, "focus", () => this.open("")],
      [this.input, "click", () => { if (!this.isOpen()) this.open("") }],
      [this.input, "input", () => this.open(this.input.value)],
      [this.input, "keydown", (event) => this.key(event)],
      [this.input, "blur", () => this.leave()],
      // A press on the list must not take the focus from the field.
      [this.popup, "mousedown", (event) => event.preventDefault()],
      [this.listbox, "click", (event) => this.pick(event)]
    ]
    this.listeners.forEach(([target, type, listener]) => target.addEventListener(type, listener))
    this.dismissed = (event) => { if (!this.popup.contains(event.target)) this.close() }
  }

  disconnect() {
    this.close()
    this.listeners?.forEach(([target, type, listener]) => target.removeEventListener(type, listener))
    this.unbuild()
  }

  unbuild() {
    this.element.querySelectorAll("[data-combobox-part='widget']").forEach((node) => node.remove())
    this.selectTarget.hidden = false
  }

  part(root, name) {
    return root.querySelector(`[data-combobox-part='${name}']`)
  }

  options() {
    return Array.from(this.selectTarget.options)
  }

  chosen() {
    return this.selectTarget.selectedOptions[0]
  }

  isOpen() {
    return this.input.getAttribute("aria-expanded") === "true"
  }

  // Shows the options whose name holds the text; the empty choice always.
  open(text) {
    const wanted = this.fold(text)
    const current = this.chosen()
    this.shown = this.options().filter((option) => option.value === "" || this.fold(option.value).includes(wanted))
    this.listbox.replaceChildren(...this.shown.map((option, index) => this.item(option, index, option === current)))
    this.empty.textContent = this.shown.some((option) => option.value !== "") ? "" : this.empty.dataset.message

    this.popup.classList.remove("hidden")
    this.input.setAttribute("aria-expanded", "true")
    this.place()
    window.addEventListener("scroll", this.dismissed, { capture: true, passive: true })
    window.addEventListener("resize", this.dismissed)

    // Typing points at the first match, opening at the current value.
    const start = wanted === "" ? this.shown.indexOf(current) : this.shown.findIndex((option) => option.value !== "")
    this.highlight(start)
  }

  close() {
    if (!this.popup) return
    this.popup.classList.add("hidden")
    this.input.setAttribute("aria-expanded", "false")
    this.input.removeAttribute("aria-activedescendant")
    this.input.value = this.chosen()?.value ?? ""
    this.active = -1
    window.removeEventListener("scroll", this.dismissed, { capture: true })
    window.removeEventListener("resize", this.dismissed)
  }

  // Leaving the field: the one entry the typed text names, else the value
  // chosen before.
  leave() {
    if (!this.popup) return
    const typed = this.fold(this.input.value)
    const current = this.chosen()?.value ?? ""
    const named = typed === "" || typed === this.fold(current) ? [] : this.options().filter((option) => option.value !== "" && this.fold(option.value) === typed)
    if (named.length === 1) this.choose(named[0])
    else this.close()
  }

  item(option, index, current) {
    const item = this.optionTemplate.cloneNode(true)
    item.id = `${this.listbox.id}-${index}`
    item.dataset.index = index
    item.setAttribute("aria-selected", "false")
    if (current) item.dataset.current = ""
    this.part(item, "label").textContent = option.textContent.trim()
    return item
  }

  highlight(index) {
    const items = Array.from(this.listbox.children)
    items.forEach((item) => item.setAttribute("aria-selected", "false"))
    this.active = items[index] ? index : -1
    if (this.active < 0) {
      this.input.removeAttribute("aria-activedescendant")
      return
    }
    const item = items[this.active]
    item.setAttribute("aria-selected", "true")
    this.input.setAttribute("aria-activedescendant", item.id)
    item.scrollIntoView({ block: "nearest" })
  }

  move(step) {
    const last = this.shown.length - 1
    if (last < 0) return
    let index = this.active + step
    if (index > last) index = 0
    if (index < 0) index = last
    this.highlight(index)
  }

  key(event) {
    const open = this.isOpen()
    switch (event.key) {
      case "ArrowDown":
        event.preventDefault()
        if (!open) this.open("")
        else if (!event.altKey) this.move(1)
        break
      case "ArrowUp":
        event.preventDefault()
        if (!open) this.open("")
        else this.move(-1)
        break
      case "Home":
      case "End":
        if (!open) return
        event.preventDefault()
        this.highlight(event.key === "Home" ? 0 : this.shown.length - 1)
        break
      case "Enter":
        // Enter on an open list chooses; it does not submit the row.
        if (!open) return
        event.preventDefault()
        if (this.active >= 0) this.choose(this.shown[this.active])
        else this.close()
        break
      case "Escape":
        if (!open) return
        event.preventDefault()
        this.close()
        break
      case "Tab":
        this.leave()
        break
    }
  }

  pick(event) {
    const item = event.target.closest("[role='option']")
    if (item) this.choose(this.shown[Number(item.dataset.index)])
  }

  choose(option) {
    if (!option) return
    const changed = this.selectTarget.value !== option.value
    this.selectTarget.value = option.value
    this.close()
    if (changed) this.selectTarget.dispatchEvent(new Event("change", { bubbles: true }))
  }

  // Case and accents ignored: "pokemon" finds "Pokémon".
  fold(text) {
    return text.normalize("NFD").replace(/\p{Diacritic}/gu, "").toLowerCase().trim()
  }

  // Under the field, or above it where the window has no room below, and
  // never across an edge of the window.
  place() {
    const gap = 4
    const field = this.input.getBoundingClientRect()
    const width = Math.max(field.width, this.popup.offsetWidth)
    const { height } = this.popup.getBoundingClientRect()
    const right = document.documentElement.clientWidth - gap
    const bottom = document.documentElement.clientHeight - gap

    let top = field.bottom + gap
    if (top + height > bottom && field.top - gap - height >= gap) top = field.top - gap - height
    const left = Math.max(gap, Math.min(field.left, right - width))

    this.popup.style.minWidth = `${Math.round(field.width)}px`
    this.popup.style.left = `${Math.round(left)}px`
    this.popup.style.top = `${Math.round(top)}px`
  }
}
