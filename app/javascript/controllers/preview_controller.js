import { Controller } from "@hotwired/stimulus"

// The small product image of an overview page (admin/shared/_thumbnail),
// shown larger beside it while a mouse pointer is over it or the link it
// stands in has keyboard focus. The larger image is the same file at the same
// URL, which the browser has loaded already for the small one.
//
// It is fixed to the window, so that the scrolling wrapper of a table does not
// cut it off, and it is placed through properties of its style object: the
// Content Security Policy (style-src 'self') refuses a style attribute in the
// markup, not those. A touch or a pen does nothing here, so that a tap opens
// the product as before; Escape, scrolling and resizing put the preview away.
let shown = null // one preview at a time

export default class extends Controller {
  static targets = ["thumbnail", "image"]

  connect() {
    this.link = this.element.closest("a")
    this.focused = () => { if (this.link.matches(":focus-visible")) this.show() }
    this.blurred = () => this.hide()
    this.dismissed = (event) => { if (event.type !== "keydown" || event.key === "Escape") this.hide() }
    this.link?.addEventListener("focus", this.focused)
    this.link?.addEventListener("blur", this.blurred)
    // A page Turbo restores from its cache may have been taken with a preview open.
    this.hide()
  }

  disconnect() {
    this.hide()
    this.link?.removeEventListener("focus", this.focused)
    this.link?.removeEventListener("blur", this.blurred)
  }

  enter(event) {
    if (event.pointerType === "mouse") this.show()
  }

  leave() {
    this.hide()
  }

  show() {
    // In the grid of a product list the picture is large already (listview_controller.js).
    if (document.documentElement.dataset.list === "grid" && this.element.closest(".product-list")) return
    const thumbnail = this.thumbnailTarget
    // A file the supplier no longer serves would only be a larger empty box.
    if (thumbnail.complete && thumbnail.naturalWidth === 0) return

    if (shown && shown !== this) shown.hide()
    shown = this
    this.imageTarget.classList.remove("hidden")
    this.place()
    window.addEventListener("scroll", this.dismissed, { capture: true, passive: true })
    window.addEventListener("resize", this.dismissed)
    document.addEventListener("keydown", this.dismissed)
  }

  hide() {
    if (shown === this) shown = null
    this.imageTarget.classList.add("hidden")
    window.removeEventListener("scroll", this.dismissed, { capture: true })
    window.removeEventListener("resize", this.dismissed)
    document.removeEventListener("keydown", this.dismissed)
  }

  // Beside the small image: on its right, on its left where the window has no
  // room on the right, and never across an edge of the window.
  place() {
    const gap = 8
    const image = this.imageTarget
    const small = this.thumbnailTarget.getBoundingClientRect()
    const { width, height } = image.getBoundingClientRect()
    const right = document.documentElement.clientWidth - gap
    const bottom = document.documentElement.clientHeight - gap

    let left = small.right + gap
    if (left + width > right) left = small.left - gap - width
    left = Math.max(gap, Math.min(left, right - width))
    const top = Math.max(gap, Math.min(small.top + (small.height - height) / 2, bottom - height))

    image.style.left = `${Math.round(left)}px`
    image.style.top = `${Math.round(top)}px`
  }
}
