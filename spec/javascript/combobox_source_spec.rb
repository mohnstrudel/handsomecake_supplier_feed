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

  it "keeps the select as the form control and follows the combobox pattern" do
    expect(code).to include('static targets = ["select", "template"]', "this.selectTarget.hidden = true", "this.selectTarget.value = option.value")
    expect(code).to include('"aria-expanded"', '"aria-activedescendant"', '"aria-selected"')
    %w[ArrowDown ArrowUp Home End Enter Escape Tab].each { |key| expect(code).to include(%("#{key}")) }
  end
end
