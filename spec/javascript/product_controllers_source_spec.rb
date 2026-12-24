require "rails_helper"

# The Stimulus controllers of a product's page (#77, PR 4a), read as text:
# the repository has no browser tests and no JavaScript runtime
# (spec/javascript/frame_controllers_source_spec.rb says why). What a spec
# can hold on to is what the source must not contain and the lines each
# behaviour rests on; the behaviour itself is looked at in a browser
# (docs/design/README.md, "Looking at it").
RSpec.describe "The controllers of the product page" do
  PRODUCT_CONTROLLERS = %w[context tabs viewer changes autogrow copy menu refresh].freeze

  def source(name) = Rails.root.join("app/javascript/controllers/#{name}_controller.js").read
  def code(name) = source(name).gsub(%r{/\*.*?\*/}m, "").gsub(%r{^\s*//.*$}, "")

  def body(name, signature)
    text = code(name)
    start = text.index(/^  (?:async )?#{Regexp.escape(signature)} \{$/) or raise "#{name}_controller.js has no method #{signature}"
    opening = text.index("{", start)
    depth = 0
    closing = (opening...text.size).find do |index|
      depth += 1 if text[index] == "{"
      depth -= 1 if text[index] == "}"
      depth.zero?
    end
    text[(opening + 1)...closing].squish
  end

  it "import Stimulus and nothing else, and are loaded by the importmap under their file names" do
    PRODUCT_CONTROLLERS.each do |name|
      expect(code(name).scan(/^\s*import .*$/)).to eq([ %(import { Controller } from "@hotwired/stimulus") ]), "#{name}_controller.js"
      expect(code(name)).to match(/export default class extends Controller/)
    end
    expect(Rails.root.join("config/importmap.rb").read).to include(%(pin_all_from "app/javascript/controllers", under: "controllers"))
  end

  it "write no markup, no style and no class, evaluate nothing, and ask no server" do
    forbidden = /innerHTML|outerHTML|insertAdjacentHTML|document\.write|createElement|\.append\(|\.prepend\(|\beval\(|new Function|\.style\b|cssText|className|classList|
                 innerText|\bfetch\(|XMLHttpRequest|sendBeacon|WebSocket|EventSource|import\(|localStorage|indexedDB|\.cookie/x

    PRODUCT_CONTROLLERS.each do |name|
      expect(code(name).scan(forbidden)).to be_empty, "#{name}_controller.js"
      expect(code(name).scan(/setAttribute\(\s*["']style/)).to be_empty, "#{name}_controller.js"
    end
    # The one text a controller writes: the product's place in the list, two numbers (#111). The reload only reads some, to know a fold and a button again.
    expect(PRODUCT_CONTROLLERS.flat_map { |name| code(name).scan(/^.*textContent = .*$/).map(&:strip) }).to eq([ "this.positionTarget.textContent = `${index + 1} of ${stored.products.length}`" ])
  end

  it "set only the attributes their behaviour needs" do
    set = PRODUCT_CONTROLLERS.to_h { |name| [ name, code(name).scan(/(?:setAttribute|toggleAttribute|removeAttribute)\("([\w-]+)"/).flatten.uniq.sort ] }

    expect(set).to eq(
      "context" => %w[hidden href], "tabs" => %w[aria-labelledby aria-pressed aria-selected data-compare data-tabs-ready hidden role tabindex], "viewer" => [],
      "changes" => %w[data-changed hidden], "autogrow" => %w[data-value], "copy" => %w[hidden], "menu" => %w[open],
      # The mark of a form that was typed in, which its own reload looks for (#51: the filters of "Shop inventory" while a reading is under way).
      # And the folds, as they were before its reload.
      "refresh" => %w[data-changed open]
    )
    # The only properties written are that text, the one beforeunload requires, and Turbo's own way to drop an answer.
    expect(PRODUCT_CONTROLLERS.flat_map { |name| code(name).scan(/\b(?!this\.)\w+\.(\w+) = /).flatten }).to eq(%w[textContent returnValue render])
  end

  describe "context" do
    let(:context) { code("context") }

    it "keeps one key of sessionStorage, read and written inside a try, and never localStorage" do
      expect(context).to include('const STORE = "hsmc:context"')
      expect(context.scan(/sessionStorage\.(\w+)\((\w+)/)).to eq([ %w[getItem STORE], %w[setItem STORE] ])
      expect(body("context", "write(context)")).to eq("try { window.sessionStorage.setItem(STORE, JSON.stringify(context)) } catch { }")
      expect(body("context", "read()")).to start_with("try { const stored = JSON.parse(window.sessionStorage.getItem(STORE))")
    end

    # A stored address is taken only where it is one of the two lists or a product's page: no other
    # path, no other host, no javascript: address can come out of the browser's storage into a link.
    it "takes a stored address only if it is one of the two lists or a product's page" do
      list = Regexp.new(context[%r{^const LIST = /(.*)/$}, 1])
      product = Regexp.new(context[%r{^const PRODUCT = /(.*)/$}, 1])

      expect([ "/admin/imports", "/admin/imports?status=review&page=2", "/admin/products", "/admin/products?q=messmer" ]).to all(match(list))
      expect([ "/admin/imports/franchises", "/admin/products/12", "/admin/settings", "https://example.com/admin/imports", "javascript:alert(1)",
               "//example.com/admin/products", "/admin/importsx", "/admin/products?q=1#x" ]).to all(satisfy { |path| !path.match?(list) })
      expect([ "/admin/products/12", "/admin/products/12/preparation" ]).to all(match(product))
      expect([ "/admin/products/12/history", "/admin/products/x", "/admin/products/12/preparation/run", "https://example.com/admin/products/12",
               "/admin/products/12?x=1" ]).to all(satisfy { |path| !path.match?(product) })
      expect(body("context", "read()")).to include("!LIST.test(stored.list)", "PRODUCT.test(href)")
      expect(body("context", "store(scroll)")).to include("PRODUCT.test(href")
    end

    it "fills Back, Previous and Next only where the product is one of the stored rows, and scrolls back once" do
      expect(body("context", "fill()")).to include("if (index < 0) return", 'this.backTarget.setAttribute("href", stored.list)')
      expect(body("context", "offer(link, href)")).to eq('if (!href) return link.setAttribute("href", href) link.removeAttribute("hidden")')
      expect(body("context", "back()")).to eq("const stored = this.read() if (this.filled && stored) this.write({ ...stored, restore: true })")
      expect(body("context", "arrive()")).to include("this.store(0)", "if (!stored || !stored.restore || stored.list !== this.here()) return")
    end
  end

  describe "tabs" do
    it "keeps its choice in sessionStorage per key, inside a try" do
      tabs = code("tabs")

      expect(tabs).to include('const STORE = "hsmc:tabs:"')
      expect(body("tabs", "remembered()")).to eq("if (!this.keyValue) return null try { return window.sessionStorage.getItem(STORE + this.keyValue) } catch { return null }")
      expect(body("tabs", "remember(id)")).to eq("if (!this.keyValue) return try { window.sessionStorage.setItem(STORE + this.keyValue, id) } catch { }")
    end

    it "hides the panels it does not show by the attribute, and moves the focus by the ARIA pattern" do
      expect(body("tabs", "show(index)")).to include('panel.toggleAttribute("hidden", !shown)', 'tab.setAttribute("tabindex", position === index ? "0" : "-1")')
      expect(body("tabs", "key(event)")).to include("ArrowRight", "ArrowLeft", "Home: 0", "End: tabs.length - 1", "tabs[next].focus()")
      # "Previous image" and "Next image" (#111): round and round, and the focus on the same button of the panel that is shown now.
      expect(body("tabs", "step(event)")).to include("(this.current + by + this.tabTargets.length) % this.tabTargets.length", "?.focus()")
      expect(body("tabs", "connect()")).to start_with("if (this.tabTargets.length === 0) return")
    end

    # Without script the server's markup is what it is: a list of images, three descriptions. Only once the tabs show
    # are the panels tab panels, each named by its tab, and their list no list (#77, PR 4a review).
    it "makes the panels tab panels, named by their tabs, only once the tabs are shown" do
      expect(body("tabs", "connect()")).to include(
        'this.groupTargets.forEach((group) => group.setAttribute("role", "none"))', 'panel.setAttribute("role", "tabpanel")',
        'if (this.tabTargets[position]) panel.setAttribute("aria-labelledby", this.tabTargets[position].id)'
      )
      views = %w[_gallery _image _descriptions].map { |name| Rails.root.join("app/views/admin/preparations/#{name}.html.erb").read }.join
      expect(views).not_to include("tabpanel")
      expect(views).not_to match(/aria-labelledby="(?:copy|image)-tab/)
    end
  end

  it "opens the large view as a modal dialog, among the dialogs the server wrote, and gives the focus back" do
    expect(body("viewer", "showAt(index)")).to include("dialogs[this.index].showModal()")
    expect(body("viewer", "closed()")).to eq("if (this.dialogTargets.some((dialog) => dialog.open)) return this.opener?.focus()")
  end

  it "asks before a changed page is left, and not after a submit" do
    expect(body("changes", "beforeVisit(event)")).to include("if (this.submitting || !this.changed()) return", "event.preventDefault()")
    expect(body("changes", "beforeUnload(event)")).to start_with("if (this.submitting || !this.changed()) return")
    expect(body("changes", "check()")).to include('form.toggleAttribute("data-changed", changed)', 'this.barTarget.toggleAttribute("hidden", !any)')
  end

  # The review of PR 4a: the handlers were pinned, not that they are registered; and a flag set by any submit stayed
  # set where Turbo's question ("Approve this image…?") was answered no, and let another form drop typed changes.
  it "registers its handlers on connect and removes them on disconnect" do
    expect(body("changes", "connect()")).to include(
      "this.unloading = (event) => this.beforeUnload(event)", "this.visiting = (event) => this.beforeVisit(event)",
      "this.sending = (event) => this.beforeSubmit(event)", "this.starting = () => this.submitStarted()", "this.ending = (event) => this.submitEnded(event)",
      'window.addEventListener("beforeunload", this.unloading)', 'document.addEventListener("turbo:before-visit", this.visiting)',
      'document.addEventListener("submit", this.sending, true)', 'document.addEventListener("turbo:submit-start", this.starting)',
      'document.addEventListener("turbo:submit-end", this.ending)'
    )
    expect(body("changes", "disconnect()")).to eq(
      'window.removeEventListener("beforeunload", this.unloading) document.removeEventListener("turbo:before-visit", this.visiting) ' \
      'document.removeEventListener("submit", this.sending, true) document.removeEventListener("turbo:submit-start", this.starting) ' \
      'document.removeEventListener("turbo:submit-end", this.ending)'
    )
  end

  it "asks before another form of a changed page is sent, and lets the visit after a submit pass only once its request was sent" do
    expect(code("changes")).to include('const QUESTION = "You have unsaved changes. Leave this page without saving them?"')
    expect(body("changes", "beforeSubmit(event)")).to eq("if (this.formTargets.includes(event.target) || !this.changed()) return if (!window.confirm(QUESTION)) event.preventDefault()")
    expect(body("changes", "submitStarted()")).to eq("this.submitting = true")
    expect(body("changes", "submitEnded(event)")).to eq("if (!event.detail.success) this.submitting = false")
    expect(code("changes").scan(/this\.submitting = true/).size).to eq(1)
    # Nothing on the page calls the controller but its check: the flag is Turbo's submit-start's, after its own question.
    views = Dir[Rails.root.join("app/views/admin/**/*.erb")].map { |path| File.read(path) }.join
    expect(views.scan(/changes#\w+/).uniq).to eq([ "changes#check" ])
  end

  it "does not reload while a person has something at hand, and looks again after its interval" do
    expect(body("refresh", "reload()")).to start_with(
      'if (this.held()) return this.schedule() this.finish() window.Turbo.visit(window.location.href, { action: "replace", refresh: { scroll: "preserve" } })'
    )
    expect(body("refresh", "schedule()")).to eq("clearTimeout(this.timer) this.timer = setTimeout(() => this.reload(), this.intervalValue)")
    expect(body("refresh", "held()")).to eq(
      %q{if (document.querySelector("form[data-changed], main dialog[open], [role='combobox'][aria-expanded='true']")) return true } +
      "return Array.from(this.edited).some((field) => field.isConnected && this.differs(field))"
    )
    expect(body("refresh", "connect()")).to include('document.addEventListener("input", this.editing)', 'document.addEventListener("change", this.editing)')
    expect(body("refresh", "differs(field)")).to include("field.checked !== field.defaultChecked", "field.value !== field.defaultValue", "option.defaultSelected")
  end

  # What is typed while the new page is on its way is not lost with the old one.
  it "drops the answer of its reload where a person began to type meanwhile" do
    expect(body("refresh", "beforeRender(event)")).to start_with("if (this.held()) { event.detail.render = () => {} this.finish() return this.schedule() }")
  end

  # The server stops writing the controller with the last reload: what puts the page back belongs to the reload, not to the element.
  it "puts scroll position, folds, focus and caret back after its own reload only, the last one too" do
    listeners = { "turbo:before-render" => "rendering", "turbo:load" => "loaded", "turbo:visit" => "left", "turbo:submit-start" => "left" }
    listeners.each do |event, name|
      expect(body("refresh", "reload()")).to include(%(document.addEventListener("#{event}", this.#{name})))
      expect(body("refresh", "finish()")).to include(%(document.removeEventListener("#{event}", this.#{name})))
      expect(body("refresh", "disconnect()")).not_to include(event)
    end
    expect(body("refresh", "disconnect()")).to include("clearTimeout(this.timer)")
    expect(body("refresh", "restore()")).to start_with("const place = this.place this.finish() if (!place || window.location.pathname !== place.path) return")
      .and include('fold.setAttribute("open", "")', 'fold.removeAttribute("open")', "this.refocus(place.focus)", "this.scrollToMark(place.mark)")
    expect(body("refresh", "refocus(focus)")).to include("element.focus({ preventScroll: true })", "element.setSelectionRange(...focus.caret)")
    expect(code("refresh")).not_to include("sessionStorage")
  end

  it "counts the words of a refused line as unsaved from the start, and keeps the field in hand clear of the bar" do
    expect(body("changes", "connect()")).to include('form.hasAttribute("data-refused") ? null : this.snapshot(form)', "if ([...this.initial.values()].includes(null)) this.check()")
    expect(body("changes", "check()")).to end_with("if (this.shownButtons() > shown) this.uncover(document.activeElement)")
    expect(body("changes", "uncover(field)")).to include('field.scrollIntoView({ block: "nearest" })')
    product = Rails.root.join("app/assets/tailwind/components/product.css").read
    expect(product.scan(/html:has\(\.savebar:not\(\[hidden\]\)\) \{\s+scroll-padding-bottom:/).size).to eq(2)
  end

  it "lets a form that no other controller watches mark itself, and nothing else" do
    expect(body("refresh", "changed(event)")).to eq('event.target.form?.setAttribute("data-changed", "")')
    # The filter form of "Shop inventory" says so, and the page "Franchises" for the forms of its rows, while an entry is being
    # created and the card reloads (#115): a category being chosen in another row must not be reset by the reload.
    # The list of "Shop inventory" says so for the choices of its rows (#51): they are fields of the form "decisions", chosen and never
    # typed, and a reading under way must not reload them away.
    views = Dir[Rails.root.join("app/views/admin/**/*.erb")].select { |path| File.read(path).include?("refresh#") }.sort
    expect(views.map { |path| Pathname(path).relative_path_from(Rails.root).to_s })
      .to eq(%w[app/views/admin/franchises/index.html.erb app/views/admin/shop_inventory/_filters.html.erb app/views/admin/shop_inventory/_list.html.erb])
    views.first(2).each { |view| expect(File.read(view).scan(/[\w>-]+refresh#\w+/)).to eq(%w[input->refresh#changed change->refresh#changed]) }
    expect(File.read(views.last).scan(/[\w>-]+refresh#\w+/)).to eq(%w[change->refresh#changed])
    expect(File.read(views[1])).to include("method: :get")
  end

  it "copies a text the server wrote and shows the word the server wrote" do
    expect(body("copy", "copy()")).to include("navigator.clipboard.writeText(this.textValue)", 'this.doneTarget.removeAttribute("hidden")')
    expect(body("autogrow", "copy()")).to eq('this.element.setAttribute("data-value", this.areaTarget.value)')
    # The key is spent on what it closed: with the profile open in the drawer, Escape leaves the drawer open (#111).
    # A panel over the page (the lists' "More filters", #111) closes when the focus goes on, and leaves the focus where it went.
    expect(body("menu", "left(event)")).to start_with("const to = event.relatedTarget if (!to || this.element.contains(to)) return").and include('position === "absolute"', 'this.element.removeAttribute("open")')
    expect(body("menu", "left(event)")).not_to include("focus()")
    expect(body("menu", "close(event)")).to include("event.stopPropagation()", 'this.element.removeAttribute("open")', "this.buttonTarget.focus()")
  end
end
