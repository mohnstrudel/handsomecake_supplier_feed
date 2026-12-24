import { Controller } from "@hotwired/stimulus"

// Back, previous and next of a product's page (owner, decision AB), kept in
// the browser's tab (sessionStorage) and nowhere else: no parameter, no
// form, no session. On a list it stores the list's address and its rows'
// product links when the list is shown, and the scroll position when a
// row's link is followed. On a product it puts the stored list behind
// "Back" and shows "2 of 12", "Previous" and "Next", where the product is one
// of the stored rows; otherwise the links the server wrote stay. A list reached by
// "Back" scrolls to the stored position once. A stored address is taken
// only if it is one of the two lists or a product's page.
const STORE = "hsmc:context"
const LIST = /^\/admin\/imports(?:\?[^#]*)?$|^\/admin\/products(?:\?[^#]*)?$/
const PRODUCT = /^\/admin\/products\/(\d+)(?:\/preparation)?$/

export default class extends Controller {
  static targets = ["link", "back", "previous", "next", "position"]
  static values = { product: String }

  connect() {
    if (this.hasBackTarget) this.fill()
    else this.arrive()
  }

  // On a list.
  arrive() {
    const stored = this.read()
    this.store(0)
    if (!stored || !stored.restore || stored.list !== this.here()) return

    requestAnimationFrame(() => window.scrollTo(0, stored.scroll))
  }

  // A click in the list: where it follows a link to a product, the list and its position are stored.
  follow(event) {
    const link = event.target.closest("a[href]")
    if (!link || !PRODUCT.test(link.getAttribute("href").split("#")[0])) return

    this.store(window.scrollY)
  }

  store(scroll) {
    const products = this.linkTargets.map((link) => link.getAttribute("href")).filter((href) => PRODUCT.test(href || ""))
    this.write({ list: this.here(), products, scroll, restore: false })
  }

  // On a product.
  fill() {
    const stored = this.read()
    if (!stored) return

    const index = stored.products.findIndex((href) => href.match(PRODUCT)[1] === this.productValue)
    if (index < 0) return

    this.filled = true
    this.backTarget.setAttribute("href", stored.list)
    this.offer(this.previousTarget, stored.products[index - 1])
    this.offer(this.nextTarget, stored.products[index + 1])
    this.positionTarget.textContent = `${index + 1} of ${stored.products.length}`
    this.positionTarget.removeAttribute("hidden")
  }

  back() {
    const stored = this.read()
    if (this.filled && stored) this.write({ ...stored, restore: true })
  }

  offer(link, href) {
    if (!href) return

    link.setAttribute("href", href)
    link.removeAttribute("hidden")
  }

  read() {
    try {
      const stored = JSON.parse(window.sessionStorage.getItem(STORE))
      if (!stored || typeof stored.list !== "string" || !LIST.test(stored.list) || !Array.isArray(stored.products)) return null

      const products = stored.products.filter((href) => typeof href === "string" && PRODUCT.test(href))
      return { list: stored.list, products, scroll: Number(stored.scroll) || 0, restore: stored.restore === true }
    } catch {
      return null
    }
  }

  write(context) {
    try { window.sessionStorage.setItem(STORE, JSON.stringify(context)) } catch { }
  }

  here() {
    return window.location.pathname + window.location.search
  }
}
