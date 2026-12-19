require "rails_helper"

# The switch "List · Grid" of the product lists (owner, decision Z; #77,
# PR 3), read as text: the repository has no browser tests and no JavaScript
# runtime (spec/javascript/frame_controllers_source_spec.rb says why). What a
# spec can hold on to is what the source must not contain and the lines each
# behaviour rests on; the behaviour itself is looked at in a browser
# (docs/design/README.md, "Looking at it").
RSpec.describe "The controller of the switch List · Grid" do
  def source(name) = Rails.root.join("app/javascript/controllers/#{name}_controller.js").read
  def code(name) = source(name).gsub(%r{/\*.*?\*/}m, "").gsub(%r{^\s*//.*$}, "")

  let(:listview) { code("listview") }
  let(:toggle) { Rails.root.join("app/views/admin/shared/_list_toggle.html.erb").read }

  def body(signature)
    start = listview.index(/^  #{Regexp.escape(signature)} \{$/) or raise "listview_controller.js has no method #{signature}"
    opening = listview.index("{", start)
    depth = 0
    closing = (opening...listview.size).find do |index|
      depth += 1 if listview[index] == "{"
      depth -= 1 if listview[index] == "}"
      depth.zero?
    end
    listview[(opening + 1)...closing].squish
  end

  it "imports Stimulus and nothing else, and is loaded by the importmap under its file name" do
    expect(listview.scan(/^\s*import .*$/)).to eq([ %(import { Controller } from "@hotwired/stimulus") ])
    expect(listview).to match(/export default class extends Controller/)
    expect(Rails.root.join("config/importmap.rb").read).to include(%(pin_all_from "app/javascript/controllers", under: "controllers"))
  end

  it "writes no markup, no style, no address and no cookie, and asks no server" do
    forbidden = /innerHTML|outerHTML|insertAdjacentHTML|document\.write|\beval\(|new Function|\.style\b|cssText|className|textContent|
                 \bfetch\(|XMLHttpRequest|sendBeacon|WebSocket|EventSource|import\(|sessionStorage|indexedDB|\.cookie|setTimeout|setInterval|
                 location|history/x

    expect(listview.scan(forbidden)).to be_empty
    expect(listview.scan(/\.(\w+) = /)).to be_empty
  end

  it "keeps one key of localStorage, read and written inside a try" do
    expect(listview).to include('const STORE = "hsmc:list"')
    expect(listview.scan(/localStorage\.\w+\([^)]*\)/)).to eq([ "localStorage.getItem(STORE)", "localStorage.setItem(STORE, layout)" ])
    expect(body("remembered()")).to eq("try { return window.localStorage.getItem(STORE) } catch { return null }")
    expect(body("remember(layout)")).to eq("try { window.localStorage.setItem(STORE, layout) } catch { }")
  end

  it "sets data-list on <html> and aria-pressed on its buttons, and no other attribute" do
    expect(listview.scan(/setAttribute\("([\w-]+)"/).flatten.uniq).to contain_exactly("data-list", "aria-pressed")
    expect(listview.scan(/removeAttribute\("([\w-]+)"/).flatten).to eq([ "data-list" ])
    expect(listview.scan(/classList\.\w+\("[\w-]+"\)/)).to eq([ 'classList.remove("hidden")' ])
    expect(body("apply(layout)")).to eq(
      'const chosen = layout === "grid" ? "grid" : "list" ' \
      'if (chosen === "grid") document.documentElement.setAttribute("data-list", "grid") ' \
      'else document.documentElement.removeAttribute("data-list") ' \
      'this.choiceTargets.forEach((button) => button.setAttribute("aria-pressed", String(button.dataset.listviewLayoutParam === chosen)))'
    )
  end

  it "shows the list unless the grid was chosen, and the switch only once it can work" do
    expect(body("connect()")).to eq('this.apply(this.remembered()) this.element.classList.remove("hidden")')
    expect(body("choose(event)")).to eq("const layout = event.params.layout if (!LAYOUTS.includes(layout)) return this.remember(layout) this.apply(layout)")
    expect(listview).to include('const LAYOUTS = ["list", "grid"]')
  end

  it "is wired by its partial: two buttons, the list pressed in the markup, hidden until the controller shows them" do
    expect(toggle).to include('data-controller="listview"', "segmented hidden")
    expect(toggle.scan(/data-listview-layout-param="(\w+)"/).flatten).to eq(%w[list grid])
    expect(toggle.scan(/data-action="([^"]+)"/).flatten.uniq).to eq([ "listview#choose" ])
    expect(toggle.scan(/aria-pressed="(\w+)"/).flatten).to eq(%w[true false])
    expect(toggle.scan(/type="(\w+)"/).flatten).to eq(%w[button button])
  end

  # In the grid the picture is large already: no larger copy beside it. The
  # dashboard's pictures keep their preview, whatever the lists show.
  it "turns the preview off in the grid of a product list, and only there" do
    preview = code("preview")
    show = preview[/^  show\(\) \{\n(.*?)\n  \}/m, 1].lines.map(&:strip).reject(&:empty?)

    expect(show.first).to eq('if (document.documentElement.dataset.list === "grid" && this.element.closest(".product-list")) return')
  end
end
