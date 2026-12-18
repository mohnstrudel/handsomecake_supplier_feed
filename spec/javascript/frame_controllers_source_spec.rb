require "rails_helper"

# The three Stimulus controllers of the frame (#77, PR 1), read as text: the
# repository has no browser tests (owner, 2026-12-18), so what a spec can hold
# on to is what their source must not contain and what it must name. What they
# do in a browser is looked at once per pull request (docs/design/README.md).
RSpec.describe "The controllers of the frame" do
  CONTROLLERS = %w[sidebar flash submit].freeze

  def source(name) = Rails.root.join("app/javascript/controllers/#{name}_controller.js").read
  def code(name) = source(name).gsub(%r{/\*.*?\*/}m, "").gsub(%r{^\s*//.*$}, "")

  it "write no markup, evaluate nothing and set no style" do
    CONTROLLERS.each do |name|
      expect(code(name).scan(/innerHTML|outerHTML|insertAdjacentHTML|document\.write|\beval\(|new Function|\.style\b|cssText|setAttribute\(\s*["']style|setTimeout\(\s*["']/))
        .to be_empty, "#{name}_controller.js"
    end
  end

  it "import Stimulus and nothing else, and ask no server" do
    CONTROLLERS.each do |name|
      expect(code(name).scan(/^\s*import .*$/)).to eq([ %(import { Controller } from "@hotwired/stimulus") ]), "#{name}_controller.js"
      expect(code(name).scan(/\bfetch\(|XMLHttpRequest|sendBeacon|WebSocket|EventSource|import\(/)).to be_empty, "#{name}_controller.js"
    end
  end

  it "are the ones the importmap loads, each registered by its file name" do
    importmap = Rails.root.join("config/importmap.rb").read

    expect(importmap).to include(%(pin_all_from "app/javascript/controllers", under: "controllers"))
    CONTROLLERS.each { |name| expect(code(name)).to match(/export default class extends Controller/) }
  end

  describe "the sidebar" do
    let(:sidebar) { code("sidebar") }

    it "closes the drawer on Escape and gives the focus back to the button that opened it" do
      expect(sidebar).to include(%("Escape"))
      expect(sidebar).to match(/aria-expanded/)
      expect(sidebar).to match(/\.focus\(/)
    end

    it "takes the page behind the open drawer out of reach, and gives it back" do
      expect(sidebar).to include("[data-sidebar-inert]")
      expect(sidebar).to include(%(setAttribute("inert", "")), %(removeAttribute("inert")))
    end

    it "says whether the sidebar is collapsed, and remembers it where the browser allows" do
      expect(sidebar).to include("aria-pressed")
      expect(sidebar.scan(/localStorage\.\w+\(/).size).to eq(2)
      expect(sidebar.scan(/try \{[^}]*localStorage/m).size).to eq(2), "each use of localStorage stands in a try"
      expect(sidebar).to include(%("hsmc:sidebar"))
    end

    it "keeps both states on <html>, where Turbo leaves them between two pages" do
      expect(sidebar).to include("document.documentElement")
      expect(sidebar).to include("sidebar").and include("drawer")
    end
  end

  describe "the form guard" do
    let(:submit) { code("submit") }

    it "refuses a second submit of a form that is on its way, and leaves a GET form alone" do
      expect(submit).to include("preventDefault").and include("aria-busy")
      expect(submit).to match(/get/i)
    end

    it "marks a Turbo form only once Turbo sends it, after its confirmation" do
      layout = Rails.root.join("app/views/layouts/admin.html.erb").read

      expect(layout).to include("turbo:submit-start->submit#busy", "turbo:submit-end->submit#done", "pageshow@window->submit#reset")
    end
  end
end
