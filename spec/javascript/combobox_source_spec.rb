require "rails_helper"

# The searchable list of the variants' table (#79) runs in a browser no spec
# starts yet (#77). What can be checked without one: that it builds no HTML
# from strings, evaluates nothing, sets no style attribute the Content
# Security Policy would refuse, needs nothing beyond Stimulus, and keeps the
# select as the form control.
RSpec.describe "combobox_controller.js" do
  let(:source) { Rails.root.join("app/javascript/controllers/combobox_controller.js").read }
  # Without its comments, so that a sentence about what it avoids is no finding.
  let(:code) { source.gsub(%r{/\*.*?\*/}m, "").gsub(%r{^\s*//.*$}, "") }

  it "builds no HTML from strings and evaluates nothing" do
    %w[innerHTML outerHTML insertAdjacentHTML document.write eval( new\ Function setAttribute("style" setAttribute('style' style.cssText].each do |needle|
      expect(code).not_to include(needle), "found #{needle}"
    end
  end

  it "imports Stimulus and nothing else" do
    expect(code.scan(/^\s*import .*$/).map(&:strip)).to eq([ 'import { Controller } from "@hotwired/stimulus"' ])
  end

  # The owner types "deluxe" and clicks Save without Enter (review of #79, F3).
  it "takes the one entry the typed text names when the field is left, and otherwise puts the chosen value back" do
    expect(code).to include('[this.input, "blur", () => this.leave()]')
    leave = code[/^  leave\(\) \{\n(.*?)^  \}/m, 1]
    expect(leave).to be_present
    expect(leave).to include("this.fold(option.value) === typed", 'option.value !== ""', "named.length === 1", "this.choose(named[0])", "else this.close()")
    tab = code[/case "Tab":\n(.*?)break/m, 1]
    expect(tab.strip).to eq("this.leave()")
    expect(code).to include('this.selectTarget.dispatchEvent(new Event("change", { bubbles: true }))')
  end

  it "selects the option the arrows point at, marks the current value apart, and says in a live region that nothing matches" do
    highlight = code[/^  highlight\(index\) \{\n(.*?)^  \}/m, 1]
    expect(highlight).to include('item.setAttribute("aria-selected", "true")', '"aria-activedescendant", item.id')
    expect(code).to include("item.dataset.current = \"\"", "this.empty.textContent = ", "this.empty.dataset.message")
  end

  it "keeps the select as the form control and follows the combobox pattern" do
    expect(code).to include('static targets = ["select", "template"]', "this.selectTarget.hidden = true", "this.selectTarget.value = option.value")
    expect(code).to include('"aria-expanded"', '"aria-activedescendant"', '"aria-selected"')
    %w[ArrowDown ArrowUp Home End Enter Escape Tab].each { |key| expect(code).to include(%("#{key}")) }
  end
end
