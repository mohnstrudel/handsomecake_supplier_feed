require "rails_helper"

# The keys of "Needs clarification" (#162), read as text, as
# spec/javascript/product_controllers_source_spec.rb says why.
RSpec.describe "The controller of the keys of a list" do
  let(:code) { Rails.root.join("app/javascript/controllers/decide_controller.js").read.gsub(%r{^\s*//.*$}, "") }

  def body(name) = code[/^  #{Regexp.escape(name)} \{\n(.*?)\n  \}/m, 1].squish

  it "imports Stimulus alone, writes no markup, no text and no style, and asks no server" do
    expect(code.scan(/^\s*import .*$/)).to eq([ %(import { Controller } from "@hotwired/stimulus") ])
    expect(code).not_to match(/innerHTML|outerHTML|insertAdjacentHTML|createElement|append\(|\.style\b|className|classList|textContent|setAttribute|\bfetch\(|XMLHttpRequest|sendBeacon|localStorage|submit\(|Turbo/)
  end

  # A choice is a click on a button the server wrote, and a save one on the form's own button: nothing a person could not do there.
  it "ticks and saves by a click on the page's own controls, and sets no value itself" do
    expect(code).not_to match(/\.checked|\.value\s*=/)
    expect(code.scan(/(\S+)\.click\(\)/).flatten).to eq(%w[control])
    expect(code.scan(/this\.press\((.*)\)$/).flatten).to eq([ %(product.querySelector("[data-action~='compare#open']")), "radio", "this.saveTarget" ])
    expect(body("choose(radio)")).to eq('if (!radio) return false const fold = radio.closest("details") if (fold) fold.open = true radio.focus() return this.press(radio)')
  end

  it "leaves a key to the browser, to a field one types in and to the large view" do
    expect(body("key(event)")).to start_with("if (event.altKey || event.ctrlKey || event.metaKey || event.isComposing) return if (event.target.closest(`dialog, ${TYPED_IN}`)) return")
    expect(code).to include(%(const TYPED_IN = "input:not([type='radio']), select, textarea, [contenteditable]"))
    expect(code).not_to match(/addEventListener|@window/)
  end

  it "saves once for a key held down, and chooses only for the product that has the focus" do
    act = body("act(key, product, held)")
    expect(act.index("if (held) return false")).to be < act.index('if (key === "s")')
    expect(act.index("if (!product) return false")).to be < act.index("this.choose(")
  end

  it "keeps the place of a save in the browser's tab, for the next page alone, read and written inside a try" do
    expect(code).to include('const PLACE = "hsmc:decide"')
    expect(code.scan(/sessionStorage\.(\w+)\((\w+)/)).to eq([ %w[setItem PLACE], %w[getItem PLACE], %w[removeItem PLACE] ])
    expect(body("saveAll(product)")).to include("try { window.sessionStorage.setItem(PLACE, JSON.stringify(place)) } catch { }")
    expect(body("takePlace()")).to start_with("try {").and end_with("} catch { return null }")
  end
end
