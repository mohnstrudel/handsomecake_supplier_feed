import { Controller } from "@hotwired/stimulus"

// Swaps the large gallery image when a thumbnail is chosen.
export default class extends Controller {
  static targets = ["main", "link", "caption"]

  select(event) {
    const { full, original } = event.currentTarget.dataset
    this.mainTarget.src = full
    this.linkTarget.href = original
    this.captionTarget.textContent = original
  }
}
