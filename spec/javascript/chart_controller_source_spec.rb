require "rails_helper"

# The controller of the dashboard's cost chart (#77, PR 2), read as text: the
# repository has no browser tests and no JavaScript runtime
# (spec/javascript/frame_controllers_source_spec.rb says why). The server
# draws the chart and words every day; the controller only shows a day's
# sentence and moves the keyboard. What is held on to here: what it must not
# contain, and each method word for word. Its behaviour is looked at in a
# browser (docs/design/README.md, "Looking at it").
RSpec.describe "The controller of the cost chart" do
  let(:source) { Rails.root.join("app/javascript/controllers/chart_controller.js").read }
  let(:code) { source.gsub(%r{/\*.*?\*/}m, "").gsub(%r{^\s*//.*$}, "") }

  def body(signature)
    start = code.index(/^  #{Regexp.escape(signature)} \{$/) or raise "chart_controller.js has no method #{signature}"
    opening = code.index("{", start)
    depth = 0
    closing = (opening...code.size).find do |index|
      depth += 1 if code[index] == "{"
      depth -= 1 if code[index] == "}"
      depth.zero?
    end
    code[(opening + 1)...closing].squish
  end

  it "imports Stimulus and nothing else, and is loaded by the importmap under its file name" do
    expect(code.scan(/^\s*import .*$/)).to eq([ %(import { Controller } from "@hotwired/stimulus") ])
    expect(code).to match(/export default class extends Controller/)
    expect(Rails.root.join("config/importmap.rb").read).to include(%(pin_all_from "app/javascript/controllers", under: "controllers"))
  end

  it "writes no markup, sets no style, evaluates nothing, asks no server and stores nothing" do
    forbidden = /innerHTML|outerHTML|insertAdjacentHTML|document\.write|\beval\(|new Function|\.style\b|cssText|classList|className|
                 \bfetch\(|XMLHttpRequest|sendBeacon|WebSocket|EventSource|import\(|localStorage|sessionStorage|indexedDB|\.cookie|setTimeout|setInterval/x

    expect(code.scan(forbidden)).to be_empty
    # The only attribute it sets is the tabindex of a day, with a constant value.
    expect(code.scan(/setAttribute\([^)]*\)/)).to eq([ 'setAttribute("tabindex", day === next ? "0" : "-1")' ])
  end

  it "has four methods and the two targets the chart names" do
    expect(code.scan(/^  (?:get |set |static )?\w+\([^)]*\) \{$/).map(&:strip)).to eq([ "connect() {", "show(event) {", "reset() {", "move(event) {" ])
    expect(code).to include('static targets = ["day", "readout"]')
  end

  it "writes a day's sentence into the readout as text, and puts the default back" do
    expect(body("connect()")).to eq("this.standard = this.readoutTarget.textContent")
    expect(body("show(event)")).to eq('this.readoutTarget.textContent = event.currentTarget.getAttribute("data-chart-text")')
    expect(body("reset()")).to eq("this.readoutTarget.textContent = this.standard")
    # Every write is one of text: a sentence can never become markup.
    expect(code.scan(/\.(\w+) = /).flatten.uniq).to contain_exactly("standard", "textContent")
  end

  it "moves the keyboard among the days with the arrows, Home and End, and keeps one stop for the Tab key" do
    expect(body("move(event)")).to eq(
      "const days = this.dayTargets const at = days.indexOf(event.currentTarget) " \
      "const to = { ArrowLeft: at - 1, ArrowRight: at + 1, Home: 0, End: days.length - 1 }[event.key] if (to === undefined) return " \
      "event.preventDefault() const next = days[Math.min(Math.max(to, 0), days.length - 1)] " \
      'days.forEach((day) => day.setAttribute("tabindex", day === next ? "0" : "-1")) next.focus()'
    )
  end

  it "is wired by the chart's markup: every action and target the partial names exists" do
    partial = Rails.root.join("app/views/admin/dashboard/_cost_chart.html.erb").read

    expect(partial).to include('data-controller="chart"')
    expect(partial.scan(/->chart#(\w+)/).flatten.uniq).to contain_exactly("show", "reset", "move")
    expect(partial.scan(/data-chart-target="(\w+)"/).flatten.uniq).to contain_exactly("day", "readout")
    expect(partial).to include("pointerenter->chart#show focusin->chart#show click->chart#show pointerleave->chart#reset focusout->chart#reset keydown->chart#move")
  end
end
