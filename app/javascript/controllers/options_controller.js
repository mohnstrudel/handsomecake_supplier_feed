import { Controller } from "@hotwired/stimulus"

// Fills a <select> with the options the page has once, in a <template>, when
// a person comes to it (#151): the page "Franchises" offers every franchise
// in every row, and the options written into each row grow with the square
// of the rows. Focus comes before a key that chooses by its letters, and a
// press before the browser opens the list, so the list is never seen short;
// a key fills it, too, for a select that had the focus before this was loaded.
// The option the action names (except) is left out: a row's own franchise.
//
// A filled select stays filled, and one that has its options is left alone:
// also on a page Turbo restores from its cache, with what was chosen in it.
//
//   <table data-controller="options">
//     <template data-options-target="template"><option value="1">…</option></template>
//     <select data-action="focus->options#fill keydown->options#fill pointerdown->options#fill" data-options-except-param="1">
//       <option value="">…</option>
//     </select>
export default class extends Controller {
  static targets = ["template"]

  fill({ currentTarget: select, params: { except } }) {
    if (select.options.length > 1) return

    const options = this.templateTarget.content.cloneNode(true)
    Array.from(options.children).find((option) => option.value === String(except))?.remove()
    select.append(options)
  }
}
