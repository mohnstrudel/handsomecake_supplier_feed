require "rails_helper"

# The controller that fills a select from the page's one list of options
# (the franchise a row is merged into; #151), read as text
# (spec/javascript/frame_controllers_source_spec.rb says why). Its behaviour
# is looked at in a browser (docs/design/README.md, "Looking at it").
RSpec.describe "The controller that fills a select" do
  let(:source) { Rails.root.join("app/javascript/controllers/options_controller.js").read }
  let(:code) { source.gsub(%r{/\*.*?\*/}m, "").gsub(%r{^\s*//.*$}, "") }

  it "imports Stimulus and nothing else" do
    expect(code.scan(/^\s*import .*$/)).to eq([ %(import { Controller } from "@hotwired/stimulus") ])
  end

  it "clones the template and writes nothing else: no markup from strings, no style, no request, nothing stored, no timer" do
    forbidden = /innerHTML|outerHTML|insertAdjacentHTML|document\.|\beval\(|new Function|\bstyle\b|cssText|classList|className|setAttribute|textContent|
                 \bfetch\(|XMLHttpRequest|sendBeacon|import\(|localStorage|sessionStorage|\.cookie|setTimeout|setInterval|location|history|dispatch/x

    expect(code.scan(forbidden)).to be_empty
    expect(code.scan(/\.(\w+) = /)).to be_empty
    expect(code).to include("this.templateTarget.content.cloneNode(true)")
  end

  it "fills a select once, and does nothing when a page is loaded or restored" do
    expect(code).to include("if (select.options.length > 1) return")
    expect(code).to include("select.append(options)")
    expect(code).not_to match(/\bconnect\(|Connected\(|Disconnected\(|initialize\(/)
  end

  it "leaves out the option the select names: a row's own franchise" do
    expect(code).to include("Array.from(options.children).find((option) => option.value === String(except))?.remove()")
  end
end
