import { Controller } from "@hotwired/stimulus"

// A switch of links inside a Turbo frame (the dashboard's 7D · 30D). Following
// one replaces what the frame holds, the link with it, and the keyboard is
// left on nothing. This controller is on the frame, which stays: once the
// frame has rendered (turbo:frame-render), it puts the focus on the link that
// is chosen now. Then only: a page that is loaded or restored moves no focus.
// And only where the focus is on nothing: whoever went on to another element
// in the meantime stays there. The page is not scrolled for it.
export default class extends Controller {
  static targets = ["chosen"]

  restore() {
    const active = document.activeElement
    if (active && active !== document.body) return
    if (this.hasChosenTarget) this.chosenTarget.focus({ preventScroll: true })
  }
}
