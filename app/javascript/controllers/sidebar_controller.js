import { Controller } from "@hotwired/stimulus"

// The drawer of the admin interface (app/views/admin/shared/_sidebar.html.erb):
// below 1024 px the rail lies over the page while <html> carries
// data-drawer="open", which the stylesheet reads (components/frame.css).
// Wider, the rail is always there and nothing here acts.
//
// Turbo replaces <body> and keeps <html>. The controller sets attributes and
// moves the focus; it builds no markup, sets no style and remembers nothing
// in the browser.
const WIDE = "(min-width: 64rem)"

// The page the drawer was opened on, and where the focus stood in it when
// Turbo last took the page away. Kept in the module, which outlives a Turbo
// visit and no reload: the drawer itself is remembered nowhere.
let openedOn = null
let focusAt = -1

export default class extends Controller {
  connect() {
    this.root = document.documentElement
    this.wide = window.matchMedia(WIDE)
    // A window that grows to the desktop's width has no drawer.
    this.widened = () => { if (this.wide.matches) this.shut() }
    this.wide.addEventListener("change", this.widened)
    // A page starts with the drawer closed. The one exception is the page the
    // drawer was opened on, drawn again while it is open: refresh_controller.js
    // visits a busy product's page every few seconds, and the drawer stays.
    if (this.isOpen && !this.wide.matches && openedOn === this.address) this.resume()
    else this.shut()
  }

  disconnect() {
    this.wide.removeEventListener("change", this.widened)
  }

  // A click anywhere in the document: the button "Menu" of the bar and the
  // backdrop are outside the sidebar and name what they do.
  control(event) {
    const control = event.target instanceof Element && event.target.closest("[data-sidebar-control]")
    if (!control) return

    if (control.dataset.sidebarControl === "open") this.open()
    else this.close()
  }

  key(event) {
    if (event.key === "Escape" && this.isOpen) {
      event.preventDefault()
      this.close()
    }
  }

  open() {
    if (this.wide.matches) return

    openedOn = this.address
    focusAt = -1
    this.root.setAttribute("data-drawer", "open")
    this.mark(true)
    const first = this.element.querySelector("nav a")
    if (first) first.focus()
  }

  // The drawer on its page drawn again: the new page behind it goes out of
  // reach, and the focus returns to where it stood in the drawer.
  resume() {
    this.mark(true)
    const target = this.stops[focusAt] || this.element.querySelector("nav a")
    if (target) target.focus()
  }

  // Closes the drawer and gives the focus back to the button that opened it.
  close() {
    if (!this.isOpen) return

    this.shut()
    const opener = this.openers[0]
    if (opener) opener.focus()
  }

  // Before Turbo caches the page: the copy it keeps has no open drawer, so
  // that "back" never shows one. <html> keeps its attribute until the next
  // page connects, which decides (connect).
  reset() {
    if (!this.isOpen) return

    focusAt = this.stops.indexOf(document.activeElement)
    this.mark(false)
  }

  shut() {
    openedOn = null
    this.root.removeAttribute("data-drawer")
    this.mark(false)
  }

  // While the drawer is open nothing behind it can be reached: the page and
  // the bar are inert, and the menu button says that it is expanded.
  mark(open) {
    this.openers.forEach((opener) => opener.setAttribute("aria-expanded", String(open)))
    document.querySelectorAll("[data-sidebar-inert]").forEach((element) => {
      if (open) element.setAttribute("inert", "")
      else element.removeAttribute("inert")
    })
  }

  get isOpen() {
    return this.root.getAttribute("data-drawer") === "open"
  }

  get address() {
    return window.location.pathname + window.location.search
  }

  // What the keyboard stops at in the sidebar, in its order.
  get stops() {
    return Array.from(this.element.querySelectorAll("a, button, summary"))
  }

  get openers() {
    return Array.from(document.querySelectorAll(`[aria-controls="${this.element.id}"]`))
  }
}
