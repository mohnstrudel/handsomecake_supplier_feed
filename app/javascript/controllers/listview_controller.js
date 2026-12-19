import { Controller } from "@hotwired/stimulus"

// The switch "List · Grid" of the two product lists (owner, decision Z; #77,
// PR 3; docs/design/README.md, "The lists"): one choice for both lists, kept
// in this browser, the list by default. The choice is an attribute of <html>,
// data-list="grid", which the stylesheet reads (the grid of .product-list and
// the variant `cards`). Turbo replaces <body> and keeps <html>, so the choice
// holds from page to page and from one list to the other.
//
// The two buttons are hidden in the markup and shown here: without JavaScript
// there is no grid and nothing to press. The controller sets two attributes
// and shows its own element; it builds no markup, sets no style, loads
// nothing and changes no address.
const STORE = "hsmc:list"
const LAYOUTS = ["list", "grid"]

export default class extends Controller {
  static targets = ["choice"]

  connect() {
    this.apply(this.remembered())
    this.element.classList.remove("hidden")
  }

  choose(event) {
    const layout = event.params.layout
    if (!LAYOUTS.includes(layout)) return

    this.remember(layout)
    this.apply(layout)
  }

  apply(layout) {
    const chosen = layout === "grid" ? "grid" : "list"
    if (chosen === "grid") document.documentElement.setAttribute("data-list", "grid")
    else document.documentElement.removeAttribute("data-list")
    this.choiceTargets.forEach((button) => button.setAttribute("aria-pressed", String(button.dataset.listviewLayoutParam === chosen)))
  }

  // A browser that refuses storage (a private window, a policy) shows the
  // list, and the switch works until the page is left.
  remembered() {
    try {
      return window.localStorage.getItem(STORE)
    } catch {
      return null
    }
  }

  remember(layout) {
    try {
      window.localStorage.setItem(STORE, layout)
    } catch {
      // Nothing to do: see remembered().
    }
  }
}
