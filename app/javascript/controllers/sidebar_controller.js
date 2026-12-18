import { Controller } from "@hotwired/stimulus"

// The sidebar of the admin interface (app/views/admin/shared/_sidebar.html.erb)
// in its two states, each an attribute of <html> that the stylesheet reads
// (the variants `rail` and `drawer` of components.css):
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

export default class extends Controller {
  static targets = ["collapse"]

  connect() {
    this.root = document.documentElement
    this.wide = window.matchMedia(WIDE)
    // A window that grows to the desktop's width has no drawer.
    this.widened = () => { if (this.wide.matches) this.shut() }
    this.wide.addEventListener("change", this.widened)
    // A page never starts with the drawer open.
    this.shut()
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

    this.root.setAttribute("data-drawer", "open")
    this.mark(true)
    const first = this.element.querySelector("nav a")
    if (first) first.focus()
  }

  // Closes the drawer and gives the focus back to the button that opened it.
  close() {
    if (!this.isOpen) return

    this.shut()
    const opener = this.openers[0]
    if (opener) opener.focus()
  }

  // Before Turbo caches the page: "back" never shows the drawer open.
  reset() {
    this.shut()
  }

  shut() {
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
