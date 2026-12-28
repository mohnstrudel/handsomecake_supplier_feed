import { Controller } from "@hotwired/stimulus"

// The large view of a product of "Shop inventory" (#165): one modal
// <dialog>, written by the server, with the product's pictures at one side
// and the listings beside it at the other, one figure of each at a time. A
// small picture opens it at itself; previous and next, or the arrow keys,
// move on one side: left and right among the listings, up and down among
// the product's pictures. A listing that shows one of these names it
// (data-own), and that one is then shown beside it. A picture loads when
// its figure is shown. Escape or "Close" close it (showModal keeps the
// focus inside), and the focus goes back to where it was opened from.
const KEYS = { ArrowLeft: ["listing", -1], ArrowRight: ["listing", 1], ArrowUp: ["own", -1], ArrowDown: ["own", 1] }

export default class extends Controller {
  static targets = ["dialog", "close", "own", "listing"]

  disconnect() {
    this.close()
  }

  open(event) {
    this.opener = event.currentTarget
    const { own, listing } = event.params
    // From a picture of the shop: at the listing that shows it, where one does.
    const showing = this.listingTargets.findIndex((figure) => own !== undefined && figure.dataset.own === String(own))
    this.show("listing", listing ?? Math.max(showing, 0))
    this.show("own", own ?? 0)
    this.dialogTarget.showModal()
  }

  previousOwn() { this.move("own", -1) }
  nextOwn() { this.move("own", 1) }
  previousListing() { this.move("listing", -1) }
  nextListing() { this.move("listing", 1) }

  key(event) {
    const move = KEYS[event.key]
    if (!move || event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return

    event.preventDefault()
    this.move(...move)
  }

  close() {
    if (this.hasDialogTarget && this.dialogTarget.open) this.dialogTarget.close()
  }

  closed() {
    this.opener?.focus()
  }

  move(side, step) {
    const figures = this.figures(side)
    if (figures.length < 2) return

    const index = figures.findIndex((figure) => !figure.hasAttribute("hidden"))
    const next = (index + step + figures.length) % figures.length
    this.show(side, next)
    if (side === "listing" && figures[next].dataset.own) this.show("own", Number(figures[next].dataset.own))
  }

  // A figure that is hidden with the focus in it hands it on: to the link of
  // the figure shown in its place, else to "Close". Lost, it would be outside
  // the dialog, and the keys would do nothing.
  show(side, index) {
    const figures = this.figures(side)
    const left = figures.find((figure, place) => place !== index && figure.contains(document.activeElement))
    figures.forEach((figure, place) => figure.toggleAttribute("hidden", place !== index))
    if (left) (figures[index]?.querySelector("a") || this.closeTarget).focus()
  }

  figures(side) {
    return side === "own" ? this.ownTargets : this.listingTargets
  }
}
