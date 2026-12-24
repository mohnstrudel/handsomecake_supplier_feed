import { Controller } from "@hotwired/stimulus"

// The sidebar of the admin interface (app/views/admin/shared/_sidebar.html.erb)
// in its two states, each an attribute of <html> that the stylesheet reads
// (the variants `rail` and `drawer` of components/frame.css):
//
//   data-sidebar="collapsed"  1024 px and wider: a rail of icons. The choice
//                             is remembered in this browser.
//   data-drawer="open"        below 1024 px: the sidebar lies over the page.
//
// Turbo replaces <body> and keeps <html>, so the rail holds from page to page
// without a flicker. The controller sets attributes and moves the focus; it
// builds no markup and sets no style.
const STORE = "hsmc:sidebar"
const WIDE = "(min-width: 64rem)"

// The page the drawer was opened on, and where the focus stood in it when
// Turbo last took the page away. Kept in the module, which outlives a Turbo
// visit and no reload: the drawer itself is remembered nowhere.
let openedOn = null
let focusAt = -1

export default class extends Controller {
  static targets = ["collapse"]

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
    this.collapsed = this.remembered() === "collapsed"
  }

  disconnect() {
    this.wide.removeEventListener("change", this.widened)
  }

  // --- the drawer

  // A click anywhere in the document: the menu button of the top bar and the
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
  // the top bar are inert, and the menu button says that it is expanded.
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

  // --- the rail

  toggle() {
    this.collapsed = !this.collapsed
    this.remember(this.collapsed ? "collapsed" : "expanded")
  }

  get collapsed() {
    return this.root.getAttribute("data-sidebar") === "collapsed"
  }

  set collapsed(value) {
    if (value) this.root.setAttribute("data-sidebar", "collapsed")
    else this.root.removeAttribute("data-sidebar")
    if (this.hasCollapseTarget) this.collapseTarget.setAttribute("aria-pressed", String(value))
  }

  // The browser may refuse its storage (private mode, a full disk): the
  // choice then holds until the page is loaded anew.
  remembered() {
    try {
      return window.localStorage.getItem(STORE)
    } catch {
      return null
    }
  }

  remember(value) {
    try {
      window.localStorage.setItem(STORE, value)
    } catch {
      // Nothing to do: see remembered().
    }
  }
}
