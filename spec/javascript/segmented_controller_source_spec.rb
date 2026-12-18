require "rails_helper"

# The controller of a switch of links in a Turbo frame (the dashboard's
# 7D · 30D; #77, PR 2), read as text (spec/javascript/
# frame_controllers_source_spec.rb says why). Following a link of the switch
# replaces what the frame holds, the link with it: the controller, on the
# frame, puts the keyboard's focus on the link that is chosen now. Its
# behaviour is looked at in a browser (docs/design/README.md, "Looking at
# it").
RSpec.describe "The controller of the switch" do
  let(:source) { Rails.root.join("app/javascript/controllers/segmented_controller.js").read }
  let(:code) { source.gsub(%r{/\*.*?\*/}m, "").gsub(%r{^\s*//.*$}, "") }
  let(:card) { Rails.root.join("app/views/admin/dashboard/_ai.html.erb").read }

  it "imports Stimulus and nothing else, and is loaded by the importmap under its file name" do
    expect(code.scan(/^\s*import .*$/)).to eq([ %(import { Controller } from "@hotwired/stimulus") ])
    expect(code).to match(/export default class extends Controller/)
    expect(Rails.root.join("config/importmap.rb").read).to include(%(pin_all_from "app/javascript/controllers", under: "controllers"))
  end

  it "writes nothing: no markup, no style, no attribute, no request, nothing stored, no timer" do
    forbidden = /innerHTML|outerHTML|insertAdjacentHTML|document\.write|\beval\(|new Function|\.style\b|cssText|classList|className|setAttribute|textContent|
                 \bfetch\(|XMLHttpRequest|sendBeacon|WebSocket|EventSource|import\(|localStorage|sessionStorage|indexedDB|\.cookie|setTimeout|setInterval|
                 location|history|scrollIntoView|scrollTo/x

    expect(code.scan(forbidden)).to be_empty
    expect(code.scan(/\.(\w+) = /)).to be_empty
  end

  it "has one method and one target, and no connect: a page that is loaded or restored moves no focus" do
    expect(code.scan(/^  (?:get |set |static )?\w+\([^)]*\) \{$/).map(&:strip)).to eq([ "restore() {" ])
    expect(code).to include('static targets = ["chosen"]')
    expect(code).not_to match(/\bconnect\(|Connected\(|Disconnected\(|initialize\(/)
  end

  it "puts the focus on the chosen link, only where the focus is on nothing, and scrolls nothing" do
    expect(code[/restore\(\) \{(.*?)\n  \}/m, 1].squish).to eq(
      "const active = document.activeElement if (active && active !== document.body) return " \
      "if (this.hasChosenTarget) this.chosenTarget.focus({ preventScroll: true })"
    )
    expect(code.scan(/\.focus\(/).size).to eq(1)
  end

  it "is wired by the card: on the frame, which stays, after the frame has rendered; the chosen link is its target" do
    expect(card).to include('turbo_frame_tag "ai-usage", class: "block", data: { controller: "segmented", action: "turbo:frame-render->segmented#restore" }')
    expect(card.scan(/->segmented#(\w+)/).flatten).to eq([ "restore" ])
    expect(card).to include('segmented_target: ("chosen" if period == days)')
    # The address follows the switch, so that a reload shows the chosen period.
    expect(card).to include('turbo_action: "advance"')
    # No inline script anywhere in the dashboard's views.
    expect(Rails.root.glob("app/views/admin/dashboard/*.erb").select { |view| view.read.match?(/<script|javascript_tag|onclick=|onfocus=/) }).to be_empty
  end
end
