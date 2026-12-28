require "rails_helper"

# The large view of "Shop inventory" (#165), read as text, as
# spec/javascript/product_controllers_source_spec.rb says why.
RSpec.describe "The controller of the pictures side by side" do
  let(:code) { Rails.root.join("app/javascript/controllers/compare_controller.js").read.gsub(%r{^\s*//.*$}, "") }

  it "imports Stimulus alone, writes no markup and no style, and asks no server" do
    expect(code.scan(/^\s*import .*$/)).to eq([ %(import { Controller } from "@hotwired/stimulus") ])
    expect(code).not_to match(/innerHTML|outerHTML|insertAdjacentHTML|createElement|append\(|\.style\b|className|classList|textContent|\bfetch\(|XMLHttpRequest|localStorage|sessionStorage|setAttribute/)
    expect(code.scan(/toggleAttribute\("([\w-]+)"/).flatten.uniq).to eq(%w[hidden])
  end

  # Lost to the page behind the dialog, the arrow keys would do nothing.
  it "looks for the focus before it hides a figure, and hands it to the link of the figure shown, or to \"Close\"" do
    show = code[/^  show\(side, index\) \{.*?\n  \}/m]
    expect(show.index("figure.contains(document.activeElement)")).to be < show.index('toggleAttribute("hidden"')
    expect(show).to include('if (left) (figures[index]?.querySelector("a") || this.closeTarget).focus()')
    expect(code).to include('static targets = ["dialog", "close", "own", "listing"]')
    expect(Rails.root.join("app/views/admin/shop_inventory/_pair.html.erb").read).to include('data-compare-target="close"')
  end

  it "opens a modal dialog, gives the focus back when it closes, and closes with the page" do
    expect(code).to include("this.dialogTarget.showModal()", "this.opener?.focus()")
    expect(code[/disconnect\(\) \{.*?\n  \}/m]).to include("this.close()")
    expect(code).to match(/const KEYS = \{ ArrowLeft: \["listing", -1\], ArrowRight: \["listing", 1\], ArrowUp: \["own", -1\], ArrowDown: \["own", 1\] \}/)
  end
end
