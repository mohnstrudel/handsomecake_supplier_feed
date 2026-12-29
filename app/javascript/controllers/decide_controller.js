import { Controller } from "@hotwired/stimulus"

// The list "Needs clarification" of "Shop inventory" without the mouse
// (#162). It does what a click on the page's own controls does and nothing
// else: it moves the focus, ticks a radio button the server wrote (each
// names its key, data-key), opens a fold, opens the large view, and clicks
// the form's own button. Nothing is ticked and nothing is saved unless a
// person pressed the key for it.
//
// The keys work only while the focus is in the list, and not in a field one
// types in, in the large view, which has keys of its own, or together with
// Control, Alt or Command: these belong to the browser.
//
// After a save by its key the next page begins where the person was: at the
// product that had the focus if it is still there, else at the next one
// that is.
const STEPS = { n: 1, p: -1 }
const PLACE = "hsmc:decide"
const TYPED_IN = "input:not([type='radio']), select, textarea, [contenteditable]"

export default class extends Controller {
  static targets = ["product", "save"]

  // The place is for the page right after the save, and for no later one.
  connect() {
    this.place = this.takePlace()
  }

  start() {
    this.focus(this.productTargets[0])
  }

  key(event) {
    if (event.altKey || event.ctrlKey || event.metaKey || event.isComposing) return
    if (event.target.closest(`dialog, ${TYPED_IN}`)) return

    const product = event.target.closest("[data-decide-target~='product']")
    const key = event.key.toLowerCase()
    if (this.act(key, product, event.repeat)) event.preventDefault()
  }

  // Whether the key was one of the list's.
  act(key, product, held) {
    if (STEPS[key]) return this.step(product, STEPS[key])
    if (held) return false
    if (key === "s") return this.saveAll(product)
    if (!product) return false
    if (key === "v") return this.press(product.querySelector("[data-action~='compare#open']"))

    return this.choose(Array.from(product.querySelectorAll("input[data-key]")).find((radio) => radio.dataset.key === key))
  }

  step(product, by) {
    const place = this.productTargets.indexOf(product)
    this.focus(this.productTargets[product ? place + by : 0])
    return true
  }

  choose(radio) {
    if (!radio) return false

    const fold = radio.closest("details")
    if (fold) fold.open = true
    radio.focus()
    return this.press(radio)
  }

  press(control) {
    if (!control) return false

    control.click()
    return true
  }

  saveAll(product) {
    const ids = this.productTargets.map((one) => one.id)
    const place = { ids, at: Math.max(ids.indexOf(product?.id), 0) }
    try { window.sessionStorage.setItem(PLACE, JSON.stringify(place)) } catch { }
    return this.press(this.saveTarget)
  }

  // Once the page is loaded, and Turbo is done with the focus.
  resume() {
    if (!this.place) return

    const { ids, at } = this.place
    this.place = null
    const next = ids.slice(at).map((id) => this.productTargets.find((one) => one.id === id)).find(Boolean)
    this.focus(next || this.productTargets.find((one) => !ids.includes(one.id)) || this.productTargets[0])
  }

  takePlace() {
    try {
      const place = window.sessionStorage.getItem(PLACE)
      window.sessionStorage.removeItem(PLACE)
      return JSON.parse(place)
    } catch { return null }
  }

  focus(product) {
    if (!product) return

    product.focus({ preventScroll: true })
    product.scrollIntoView({ block: "start" })
  }
}
