require "rails_helper"

# The three Stimulus controllers of the frame (#77, PR 1), read as text. The
# repository has no browser tests (owner, 2026-12-18) and no JavaScript
# runtime, so no spec runs them. What a spec can hold on to is their source:
# what it must not contain, and the lines each behaviour rests on, method by
# method and word for word. A change of one of those lines fails here, and
# whoever makes it looks at the behaviour in a browser again
# (docs/design/README.md, "Looking at it"), which is where it is proven.
RSpec.describe "The controllers of the frame" do
  CONTROLLERS = %w[sidebar flash submit].freeze

  def source(name) = Rails.root.join("app/javascript/controllers/#{name}_controller.js").read
  def code(name) = source(name).gsub(%r{/\*.*?\*/}m, "").gsub(%r{^\s*//.*$}, "")

  # The body of a method of a controller, without its comments and with its
  # white space squeezed: `sent(event) { … }`, `get stops() { … }`.
  def body(name, signature)
    text = code(name)
    start = text.index(/^  #{Regexp.escape(signature)} \{$/) or raise "#{name}_controller.js has no method #{signature}"
    opening = text.index("{", start)
    depth = 0
    closing = (opening...text.size).find do |index|
      depth += 1 if text[index] == "{"
      depth -= 1 if text[index] == "}"
      depth.zero?
    end
    text[(opening + 1)...closing].squish
  end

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

  describe "the flash" do
    it "removes its own element on Dismiss, and does nothing else" do
      expect(body("flash", "dismiss()")).to eq("this.element.remove()")
      expect(code("flash").scan(/^  (?:get |set |static )?\w+\([^)]*\) \{$/).map(&:strip)).to eq([ "dismiss() {" ])
      expect(code("flash")).not_to match(/setTimeout|setInterval/)
    end
  end

  describe "the sidebar's drawer" do
    it "opens on a narrow screen only, takes the page out of reach and moves the focus to the first entry" do
      expect(body("sidebar", "open()")).to eq(
        'if (this.wide.matches) return openedOn = this.address focusAt = -1 this.root.setAttribute("data-drawer", "open") this.mark(true) ' \
        'const first = this.element.querySelector("nav a") if (first) first.focus()'
      )
    end

    it "closes, and gives the focus back to the button that opened it" do
      expect(body("sidebar", "close()")).to eq("if (!this.isOpen) return this.shut() const opener = this.openers[0] if (opener) opener.focus()")
      expect(body("sidebar", "get openers()")).to eq('return Array.from(document.querySelectorAll(`[aria-controls="${this.element.id}"]`))')
    end

    it "makes the page behind it inert while it is open, and reachable again when it shuts" do
      expect(body("sidebar", "mark(open)")).to eq(
        'this.openers.forEach((opener) => opener.setAttribute("aria-expanded", String(open))) ' \
        'document.querySelectorAll("[data-sidebar-inert]").forEach((element) => { ' \
        'if (open) element.setAttribute("inert", "") else element.removeAttribute("inert") })'
      )
      expect(body("sidebar", "shut()")).to eq('openedOn = null this.root.removeAttribute("data-drawer") this.mark(false)')
    end

    it "closes on Escape, on the backdrop and on a window that grows wide" do
      expect(body("sidebar", "key(event)")).to eq('if (event.key === "Escape" && this.isOpen) { event.preventDefault() this.close() }')
      expect(body("sidebar", "control(event)")).to eq(
        'const control = event.target instanceof Element && event.target.closest("[data-sidebar-control]") if (!control) return ' \
        'if (control.dataset.sidebarControl === "open") this.open() else this.close()'
      )
      expect(body("sidebar", "connect()")).to include("this.widened = () => { if (this.wide.matches) this.shut() }", 'this.wide.addEventListener("change", this.widened)')
      expect(body("sidebar", "get isOpen()")).to eq('return this.root.getAttribute("data-drawer") === "open"')
    end

    it "starts a page closed, but for the page it was opened on, drawn again" do
      expect(body("sidebar", "connect()")).to include("if (this.isOpen && !this.wide.matches && openedOn === this.address) this.resume() else this.shut()")
      expect(body("sidebar", "resume()")).to eq('this.mark(true) const target = this.stops[focusAt] || this.element.querySelector("nav a") if (target) target.focus()')
      expect(body("sidebar", "get address()")).to eq("return window.location.pathname + window.location.search")
    end

    it "leaves no open drawer in the copy of a page Turbo keeps" do
      expect(body("sidebar", "reset()")).to eq("if (!this.isOpen) return focusAt = this.stops.indexOf(document.activeElement) this.mark(false)")
    end

    it "remembers the drawer in the module alone: no storage, no cookie" do
      expect(code("sidebar")).to include("let openedOn = null", "let focusAt = -1")
      expect(code("sidebar").scan(/Storage\.\w+|document\.cookie/)).to eq(%w[Storage.getItem Storage.setItem])
    end
  end

  describe "the sidebar's rail" do
    it "says whether the sidebar is collapsed, on <html> and on its button" do
      expect(body("sidebar", "toggle()")).to eq('this.collapsed = !this.collapsed this.remember(this.collapsed ? "collapsed" : "expanded")')
      expect(body("sidebar", "get collapsed()")).to eq('return this.root.getAttribute("data-sidebar") === "collapsed"')
      expect(body("sidebar", "set collapsed(value)")).to eq(
        'if (value) this.root.setAttribute("data-sidebar", "collapsed") else this.root.removeAttribute("data-sidebar") ' \
        'if (this.hasCollapseTarget) this.collapseTarget.setAttribute("aria-pressed", String(value))'
      )
      expect(body("sidebar", "connect()")).to include("this.root = document.documentElement", 'this.collapsed = this.remembered() === "collapsed"')
    end

    it "remembers the choice where the browser allows, each use of its storage in a try" do
      expect(code("sidebar")).to include('const STORE = "hsmc:sidebar"')
      expect(body("sidebar", "remembered()")).to eq("try { return window.localStorage.getItem(STORE) } catch { return null }")
      expect(body("sidebar", "remember(value)")).to eq("try { window.localStorage.setItem(STORE, value) } catch { }")
      expect(code("sidebar").scan(/localStorage/).size).to eq(2)
    end
  end

  describe "the form guard" do
    it "refuses a second submit of a form that is on its way, and marks a form the browser sends itself" do
      expect(body("submit", "sent(event)")).to eq(
        [
          "const form = event.target if (!this.writes(form, event.submitter)) return",
          "if (form.hasAttribute(MARK)) { event.preventDefault() event.stopPropagation() }",
          %q|else if (form.closest('[data-turbo="false"]')) { form.setAttribute(MARK, "browser")|,
          "this.timers.set(form, setTimeout(() => this.release(form), LIMIT)) }"
        ].join(" ")
      )
      expect(code("submit")).to include('const MARK = "data-sending"')
    end

    it "leaves a form that only reads alone" do
      expect(body("submit", "writes(form, submitter)")).to eq(
        "if (!(form instanceof HTMLFormElement)) return false " \
        'const method = (submitter && submitter.getAttribute("formmethod")) || form.getAttribute("method") || "get" ' \
        'return method.toLowerCase() !== "get"'
      )
    end

    it "marks a form Turbo sends once Turbo sends it, after its confirmation, and releases it when Turbo is done" do
      expect(body("submit", "busy(event)")).to eq(
        'const form = event.target if (this.writes(form, event.detail.formSubmission.submitter)) form.setAttribute(MARK, "turbo")'
      )
      expect(body("submit", "done(event)")).to eq("this.release(event.target)")
      expect(body("submit", "release(form)")).to eq("clearTimeout(this.timers.get(form)) this.timers.delete(form) form.removeAttribute(MARK)")
    end

    # A form sent without Turbo normally ends with a new page. Where the answer
    # is none (a download, a 204), three things release it.
    it "never leaves a form the browser sent disabled for good: a time limit, the page shown again, the tab back in front" do
      expect(code("submit")).to include("const LIMIT = 10000")
      expect(body("submit", "sent(event)")).to include("setTimeout(() => this.release(form), LIMIT)")
      expect(body("submit", "reset()")).to eq("this.element.querySelectorAll(`form[${MARK}]`).forEach((form) => this.release(form))")
      expect(body("submit", "returned()")).to eq(
        'if (document.visibilityState !== "visible") return ' \
        'this.element.querySelectorAll(`form[${MARK}="browser"]`).forEach((form) => this.release(form))'
      )
      expect(body("submit", "disconnect()")).to eq("this.reset()")
    end

    it "is wired on <body> of both layouts to the five events it rests on" do
      wiring = 'data-controller="submit"'
      actions = "submit->submit#sent turbo:submit-start->submit#busy turbo:submit-end->submit#done pageshow@window->submit#reset visibilitychange@document->submit#returned"

      %w[admin admin_login].each do |layout|
        html = Rails.root.join("app/views/layouts/#{layout}.html.erb").read.squish

        expect(html).to include(wiring), layout
        expect(html).to include(%(data-action="#{actions}")), layout
      end
    end

    it "does not use aria-busy, which Turbo sets on every form it sends, the filters included" do
      expect(code("submit")).not_to include("aria-busy")
    end
  end
end
