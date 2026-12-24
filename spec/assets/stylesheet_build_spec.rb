require "rails_helper"
require "open3"

# The stylesheet as the app serves it (#77; docs/design/README.md). The
# Tailwind binary of the bundle compiles the entry file once per run, into
# tmp/ and without the network; Propshaft then resolves what it names. What is
# checked: that the fonts are the app's own files, that nothing in the stylesheet
# points at another host, and that the parts the frame rests on are there.
RSpec.describe "The stylesheet", type: :request do
  # The files as their project released them (Barlow 1.422, docs/design/LICENSES.md), unchanged: family, weight, SHA-256.
  FONT_FILES = {
    "Barlow-Regular.woff2" => [ "Barlow", 400, "2a74a99f47e8234a4bf31a1e63b7bc2d8edf7ab069cd90b89fcd9c0bed7332f0" ],
    "Barlow-Medium.woff2" => [ "Barlow", 500, "8f6ce1b19d88ad3eb7b435758e111c3a7b295e15c6e631abc6b3057f4754f1ae" ],
    "Barlow-SemiBold.woff2" => [ "Barlow", 600, "fb08e02f3c06ae4749e5e8fe745ff46815b20169eaf295f11efdc41eb9e66c6e" ],
    "BarlowCondensed-SemiBold.woff2" => [ "Barlow Condensed", 600, "21a97c42410e968fbb5bd5d413ad1da01c21d1efce0eb51f03cdcbc899c51459" ],
    "BarlowCondensed-Bold.woff2" => [ "Barlow Condensed", 700, "b8c0e6116eab19c30e2529326bc6a459e7c851a9881acc7215dab22ec8014176" ]
  }.freeze

  def self.compiled
    @compiled ||= begin
      output = Rails.root.join("tmp/stylesheet_build_spec#{ENV['TEST_ENV_NUMBER']}/tailwind.css")
      command = [ Tailwindcss::Ruby.executable, "--input", Rails.root.join("app/assets/tailwind/application.css").to_s, "--output", output.to_s ]
      log, status = Open3.capture2e(*command, chdir: Rails.root.to_s)
      raise "tailwindcss failed:\n#{log}" unless status.success?

      output.read
    end
  end

  # Without its comments: the banner of Tailwind names its website. A mixed colour is written twice, for browsers
  # without `color-mix` and in a nested `@supports`, which is unfolded here: a rule is read as one block.
  let(:css) { self.class.compiled.gsub(%r{/\*.*?\*/}m, "").gsub(/@supports \(color: color-mix\([^{]*\{([^{}]*)\}/, '\1') }
  let(:assets) { Rails.application.assets }
  # The stylesheet as Propshaft hands it out: asset URLs resolved to their digested paths.
  let(:served) do
    stylesheet = Propshaft::Asset.new(Rails.root.join("app/assets/builds/tailwind.css"), logical_path: "tailwind.css", load_path: assets.load_path)
    Propshaft::Compiler::CssAssetUrls.new(assets).compile(stylesheet, css)
  end

  it "declares the five fonts from the app's own files, and shows the system font until they are there" do
    faces = css.scan(/@font-face\s*\{[^}]*\}/)

    expect(faces.size).to eq(FONT_FILES.size)
    FONT_FILES.each do |file, (family, weight, _)|
      face = faces.find { |own| own.include?("/#{file}") }
      expect(face).to be_present, file
      expect(face).to match(/font-family:\s*"?#{family}"?;/).and match(/font-weight:\s*#{weight};/).and include("font-display: swap")
      expect(face).to match(%r{src:\s*url\(["']?/#{Regexp.escape(file)}["']?\)\s*format\("woff2"\)})
      expect(served).to include(%(url("/assets/#{assets.load_path.find(file).digested_path}"))), file
      expect(served).not_to match(%r{url\(["']?/#{Regexp.escape(file)}}), file
    end
    # The browser draws no weight the files do not have.
    expect(declarations("body").join).to include("font-synthesis: none;")
  end

  # The dashboard on a narrow phone (320 px) and with long names (#111, step 2).
  it "breaks a long name inside its tile, and puts what came of a run under its name and the price under the state on a phone" do
    expect(css).to match(/\.dash-name,\s*\.names-link,\s*\.latest-table \[data-cell="product"\]\s*\{\s*overflow-wrap: anywhere;/)
    expect(css).to match(/\.dash-table\.feeds-table \[data-cell="result"\]\s*\{\s*grid-column: 1 \/ -1;/)
    expect(css).to match(/@media \(width < 24rem\)\s*\{[^@]*\.dash-table\.latest-table \[data-cell="price"\]\s*\{\s*grid-column: 2 \/ -1;/)
  end

  it "points at no other host and imports nothing at run time" do
    # Arrays, so that a failure shows what was found and not the stylesheet.
    expect(css.scan(%r{https?:[^\s"')]*}i)).to be_empty
    expect(css.scan(%r{url\(\s*["']?//[^)]*})).to be_empty
    expect(css.scan(/@import[^;]*/)).to be_empty
    # Every URL of the stylesheet is a font's.
    expect(css.scan(/url\(([^)]*)\)/).flatten.map { |url| url.delete(%("')) }.uniq).to match_array(FONT_FILES.keys.map { |file| "/#{file}" })
  end

  it "holds the tokens as custom properties" do
    design_tokens.each do |name, value|
      expect(css.match?(/#{Regexp.escape(name)}:\s*#{Regexp.escape(value)}/i)).to be(true), "#{name} is missing or has another value"
    end
  end

  it "sets a ground's six colours on <body>, and holds no class of Tailwind's zinc scale" do
    %w[sage mist].each do |ground|
      block = declarations("body[data-ground='#{ground}']") + declarations(%(body[data-ground="#{ground}"]))
      ground_tokens(ground).each { |name, value| expect(block.join).to match(/#{name}: #{value};/i), "#{name} of #{ground}" }
    end
    expect(declarations("body").join).to include("background-color: var(--color-canvas);")
    expect(css).not_to include("zinc")
  end

  it "holds the components and the state of the frame" do
    classes = %w[btn btn-primary btn-secondary btn-danger btn-ghost btn-sm card card-title card-link field field-sm field-label page-title
                 flash flash-notice flash-alert skip-link label-text note tape btn-main btn-icon
                 rail nav-item nav-item-child avatar phonebar phonebar-item rail-profile ground-item] + %w[success review error info ai neutral].map { |tone| "badge-#{tone}" }

    expect(classes.reject { |name| css.match?(/\.#{name}[\s,:{>]/) }).to be_empty
    # The rail is always the same: nothing collapses it (#111).
    expect(css.scan(/\[data-(?:sidebar|drawer)="?[a-z]+"?\]/).uniq).to eq([ '[data-drawer="open"]' ])
  end

  # docs/design/README.md, "The further pages".
  it "holds the components of the further pages" do
    classes = %w[table-frame table-stack cell-wide table-top table-scroll table-runs count-some count-bad facts code-box steps run-figure
                 wait-list page-jumps choice row-link prompt-frame franchise-cell]

    expect(classes.reject { |name| css.match?(/\.#{name}[\s,:{>]/) }).to be_empty
  end

  # The dashboard (#77, PR 2; docs/design/README.md, "Components").
  it "holds the components of the dashboard" do
    classes = %w[pill status-line stats stat stat-wait stat-label stat-value stat-note dash-columns dash-pair dash-tile dash-table dash-ladder
                 numbers-strip number-link budgets list-row icon-tile segmented segmented-item meter meter-full disclosure
                 chart-plot chart-grid chart-label chart-label-today chart-bar chart-bar-today chart-gap chart-day chart-value chart-floor] +
      %w[success review error info ai neutral].map { |tone| "icon-tile-#{tone}" }

    expect(classes.reject { |name| css.match?(/\.#{name}[\s,:{>\[]/) }).to be_empty
  end

  # The product lists (#77, PR 3; docs/design/README.md, "The lists").
  it "holds the components of the lists and the layout of their grid" do
    classes = %w[tabs tab tab-count chip thumb thumb-image thumb-empty thumb-preview product-list product-list-frame]

    expect(classes.reject { |name| css.match?(/\.#{name}[\s,:{>\[]/) }).to be_empty
    # The variant `cards:` of a view, and the grid it switches the list to.
    expect(css).to include('[data-list="grid"] .product-list tbody')
    expect(declarations(".product-list-frame").join).to include("container: product-list / inline-size;")
    expect(css).to match(/@container product-list \(width < 61rem\)/).and match(/@container product-list \(width >= 36rem\)/)
    expect(declarations('[data-list="grid"] .product-list .thumb').join).to include("width: 100%;", "aspect-ratio: 3 / 4;")
    expect(declarations(".thumb").join).to include("width: 3rem;", "height: 4rem;", "flex: none;")
    expect(declarations(".thumb-empty").join).to include("background-color: var(--color-subtle);")
    expect(declarations(".thumb-preview").join).to include("position: fixed;", "pointer-events: none;")
  end

  # The screenshots of PR 3 found a card of 172 px whose name was held at 224 px by a utility on the cell (min-w-56),
  # which beats a component: the page scrolled sideways on a phone and names ran into the next card.
  it "keeps the product's column wide in the table only, and sets it free in a block and in a card" do
    table = declarations('.product-list td[data-cell="product"]')

    expect(table).to include("min-width: 14rem;", a_string_including("min-width: 0;"))
    expect(declarations('[data-list="grid"] .product-list td').join).to include("min-width: 0;")
    # A card's cells are one column as wide as the card, also below 56 rem, where a row of the list wraps and centres
    # them: else the placeholder of a product without an approved image has no width, or no height, at all.
    expect(declarations('[data-list="grid"] .product-list tbody tr').join).to include("align-items: stretch;", "flex-wrap: nowrap;")
    expect(css.index('[data-list="grid"] .product-list td {')).to be > css.index(/\.product-list td\[data-cell="product"\]\s*\{\s*min-width: 14rem;/)
    # An empty reason or attention cell is left out of a block (below 56 rem) as of a card: no stray dash.
    expect(css).to match(%r{@container product-list (?:\(width < 61rem\)|not \(min-width: ?61rem\))\s*\{\s*\.\\@max-\\\[61rem\\\]\\/product-list\\:hidden\s*\{\s*display: ?none;?\s*\}})
    rows = Rails.root.glob("app/views/admin/{imports,products}/_row.html.erb")
    expect(rows.size).to eq(2)
    expect(rows.select { |file| file.read.match?(/\bmin-w-/) }).to eq([])
  end

  it "marks the current tab, a filter's chip and the pressed button of a switch by their state, in colours that can be read" do
    expect(declarations('.tab[aria-current="true"]').join).to include("background-color: var(--color-primary-deep);", "color: var(--color-card);")
    expect(declarations(".chip").join).to include("background-color: var(--color-accent-soft);", "color: var(--color-primary);")
    expect(declarations(".tab").join).to include("color: var(--color-ink);", "background-color: var(--color-card);")
    expect(declarations('.segmented-item[aria-pressed="true"]')).to eq(declarations('.segmented-item[aria-current="true"]'))
    expect(declarations('.segmented-item[aria-current="true"]').join).to include("background-color: var(--color-primary-deep);", "color: var(--color-card);")
  end

  # What a colour means (docs/design/README.md, "Colours"): amber is a value a model wrote and nothing else, petrol is
  # what is chosen, and the tape is what waits for a person.
  it "keeps the model's amber, the petrol of what is chosen and the yellow of the tape apart" do
    rules = css.scan(/(?:^|\})\s*([^{}@]+)\{([^{}]*)\}/).map { |selectors, own| [ selectors.squish, own ] }
    amber = rules.select { |_, own| own.match?(/var\(--color-ai-(?:soft|ink)\)/) }.map(&:first)

    expect(amber).not_to be_empty
    expect(amber.reject { |selector| selector.match?(/\A[^,]*(?:-ai\b|ai-soft|ai-ink|ai-mark)/) }).to eq([])
    expect(declarations(".tape").join + declarations(".tape::before").join).to include("var(--color-tape)")
  end

  # The review of step 3 of #111: going back with Shift+Tab, 80 stops of a list lay behind its sticky head.
  it "keeps what the keyboard goes back to clear of the head that stays at the top of a list" do
    head = declarations(".product-list thead").join
    expect(head).to include("position: sticky;", "top: 0;")
    room = css[/html\s*\{\s*scroll-padding-top:\s*([\d.]+)rem;/, 1]
    # The head: 0.5 rem, a line of 1.125 rem, 0.25 rem and its rule; the rest is room for the focus ring.
    expect(room.to_f).to be >= 2.5
  end

  # The same review: the link over a product's whole cell lay on its key and SKUs, which could not be selected on a phone.
  it "lays the line of keys above the link that covers a product's cell on a touch screen" do
    expect(css).to match(/a\.list-name::after\s*\{[^}]*position: absolute;/)
    expect(css).to match(/\.product-list :is\(\.list-keys, ?\.list-id\)\s*\{[^}]*position: relative;[^}]*z-index: 1;/)
  end

  it "shows a line above a list while it loads, and its word to who asked for less motion, by the attribute Turbo sets and not by aria-busy" do
    line = declarations("turbo-frame[busy]::before")
    expect(line.first).to include("height: 3px;", "animation: busy-line")
    expect(line.last).to include('content: "Loading…";')
  end

  # Owner, decision S: the figures of the dashboard's strip stand in two compact columns on a phone.
  it "draws the strip's figures in two columns below 960 px, the first alone above them, and the numbers smaller" do
    block = css[/@media \(width < 60rem\)\s*\{\s*\.stats\s*\{.*?\n  \}/m]

    expect(block).to be_present
    expect(block).to include("grid-template-columns: repeat(2, minmax(0, 1fr));", "font-size: 2.75rem;")
    expect(declarations(".stats > li:first-child").join).to include("grid-column: 1 / -1;")
  end

  # From 768 px the entries of the status line stand in a row with a divider between two of them. Which entry
  # starts a row when they wrap is the browser's to decide, so no entry is told apart by its place: every entry
  # draws its divider at its start, and the list is moved left by a divider and its room and cut off there.
  it "starts no row of the status line with a divider, the first row's or a wrapped one's" do
    row = css[/@media \(width >= 48rem\)\s*\{\s*\.status-line > ul\s*\{.*?\}\s*\.status-line > ul > li\s*\{.*?\}\s*\}/m]
    expect(row).to be_present
    list = row[/\.status-line > ul\s*\{(.*?)\}/m, 1].squish
    entry = row[/\.status-line > ul > li\s*\{(.*?)\}/m, 1].squish

    expect(entry).to eq("padding-inline-start: 1rem; border-inline-start: 1px solid var(--color-line-strong);")
    expect(list).to include("flex-wrap: wrap;", "margin-inline-start: calc(-1rem - 1px);", "clip-path: inset(-0.5rem -0.5rem -0.5rem 0.5rem);", "gap: 0.5rem 1rem;")
    # No entry is an exception by its place in the list: the first of a wrapped row is not the first child.
    expect(css.scan(/\.status-line[^{}]*(?:first-child|last-child|nth-child|first-of-type)[^{}]*\{/)).to be_empty
    # Below 768 px the entries stand under each other, without a divider.
    expect(declarations(".status-line > ul").first).to include("flex-direction: column;")
    expect(declarations(".status-line > ul > li").first).not_to include("border")
  end

  # A figure is a white tile like every other; the first is on the tape's yellow while something waits (#111).
  it "draws a figure in ink on a tile, and in ink on the tape's yellow where something waits" do
    expect(declarations(".stat").join).to include("background-color: var(--color-card);", "color: var(--color-ink);")
    expect(declarations(".stat-wait").join).to include("var(--color-tape)")
    expect(declarations(".stat-wait .stat-note").join).to include("color: var(--color-ink);")
    expect(declarations(".stat-value").join).to include("font-family: var(--font-display);")
  end

  it "draws the chart's bars in two tones of one colour, and its text never in a bar's colour" do
    expect(declarations(".chart-bar").join).to include("fill: var(--color-chart-bar);")
    expect(declarations(".chart-bar-today")).to eq([ "fill: var(--color-primary-deep);" ])
    expect(declarations(".chart-label").join).to include("fill: var(--color-muted);")
    expect(declarations(".chart-label-today").join).to include("fill: var(--color-ink);")
    expect(css.index(/\.chart-bar-today\s*\{/)).to be > css.index(/\.chart-bar\s*\{/)
  end

  # The chart's card is narrow on a phone and beside another card in a small window: its own width decides.
  it "hides the labels a narrow chart has no room for by the chart's own width, and lets a label reach past its day" do
    expect(declarations(".chart").join).to include("container-type: inline-size;")
    expect(css).to match(/@container\s*\(max-width:\s*26rem\)\s*\{\s*\.chart-label-wide\s*\{\s*display:\s*none;?\s*\}/)
    expect(declarations(".chart-plot > svg").join).to include("overflow: visible;")
  end

  it "styles a budget's bar alike in every browser, and a used-up one in the error tone" do
    %w[.meter::-webkit-progress-value .meter::-moz-progress-bar].each { |selector| expect(declarations(selector).join).to include("background-color: var(--color-primary);") }
    %w[.meter-full::-webkit-progress-value .meter-full::-moz-progress-bar].each { |selector| expect(declarations(selector)).to eq([ "background-color: var(--color-error-ink);" ]) }
    expect(declarations(".meter").join).to match(/appearance: none;/)
  end

  # A rule of the compiled stylesheet whose selector list holds this selector: its declarations.
  def declarations(selector)
    css.scan(/(?:^|\})\s*([^{}@]+)\{([^{}]*)\}/).filter_map { |selectors, block| block.squish if selectors.split(",").map(&:squish).include?(selector) }
  end

  # The plan of #77, as it is in the new look (#111): no button that writes for good is petrol or yellow.
  it "draws the danger key in the error colour, never in the primary one" do
    own = declarations(".btn-danger")

    expect(own.size).to eq(2)
    expect(own.last).to include("--key-face: var(--color-error-ink);")
    expect(own.last).not_to match(/primary|tape/)
    # After the rule it shares with the primary key, so that it is the one that holds.
    expect(css.index(/^\s*\.btn-danger \{/)).to be > css.index(/\.btn-primary,\s*\.btn-danger,/)
    expect(contrast(token("card"), token("error-ink"))).to be >= 4.5
  end

  it "shows a form that is being sent on its buttons, and leaves a form Turbo only reads with alone" do
    faded = declarations("form[data-sending] .btn")

    expect(faded.size).to eq(1)
    expect(faded.first).to include("color: var(--color-disabled);", "background-color: var(--color-subtle);", "cursor: not-allowed;", "transform: none;", "box-shadow: none;")
    # A colour that can be read, no fading.
    expect(faded.first).not_to include("opacity")
    expect(declarations(".btn:disabled")).to eq(faded)
    # Turbo sets aria-busy on every form it sends, the filters included: no rule may hang on it.
    expect(css.scan(/[^{}]*aria-busy[^{}]*\{/)).to be_empty
  end

  it "writes a placeholder in the muted colour at full strength" do
    expect(declarations(".field::placeholder")).to eq([ "color: var(--color-muted); opacity: 1;" ])
    expect(contrast(token("muted"), token("card"))).to be >= 4.5
  end

  it "switches every transition and movement off for people who asked for less motion" do
    block = css[/@media \(prefers-reduced-motion:\s*reduce\)\s*\{(.*?\n)\}/m, 1]

    expect(block).to be_present
    expect(block).to match(/transition:\s*none\s*!important/).and match(/animation:\s*none\s*!important/).and match(/transform:\s*none\s*!important/)
    expect(block).to include(".btn", ".card-link", ".stat", ".ai-card")
    # Every component that moves on hover or press is held still there (#77, PR 4a review: the cards of the product's head).
    moving = css.scan(/(?:^|\})\s*\.([\w-]+):(?:hover|active)[^{}]*\{[^{}]*transform:\s*translate/).flatten.uniq
    expect(moving).to include("ai-card")
    # A variant (btn-primary) is held by its component's class (btn), which every element of it carries.
    held = ->(name) { name.split("-").each_index.any? { |last| block.match?(/\.#{Regexp.escape(name.split('-')[0..last].join('-'))}[\s,{]/) } }
    expect(moving.reject(&held)).to eq([])
  end

  # The screenshots of PR 4a at 390 px: the descriptions' three tabs with their words were wider than the screen.
  it "keeps a tab's word off below 640 px, where three tabs with their words do not fit" do
    phone = css.scan(/@media\s*\((?:width\s*<\s*40rem|max-width:\s*39\.9\d*rem)\)\s*\{((?:[^{}]*\{[^{}]*\})*)[^{}]*\}/m).flatten.join
    expect(phone).to match(/\.tabline-note\s*\{\s*display:\s*none;?\s*\}/)
  end

  it "shows one ring where the keyboard is" do
    expect(css.scan(/^\s*:focus-visible\s*\{[^}]*\}/).map(&:squish)).to eq([ ":focus-visible { outline: 3px solid var(--color-primary); outline-offset: 2px; }" ])
    # The petrol ring is lost on the petrol rail: the tape's yellow is the ring there.
    ring = css.scan(/(?:^|\})\s*([^{}@]+)\{([^{}]*)\}/).select { |_, own| own.include?("outline-color: var(--color-tape)") }.map(&:first).join(" ")
    expect(ring).to include(".rail", ".phonebar")
  end

  # A finger needs 44 px (#111), on a phone and on any screen that is touched.
  it "gives a button, a field, a tab and a chip 44 px where a finger is" do
    touched = css[/@media \(width < 48rem\) or \(pointer: ?coarse\)\s*\{.*?min-height: 2\.75rem/m]

    expect(touched).to be_present
    expect(touched).to include(".btn", ".field", ".tab", ".chip", ".segmented-item")
  end

  it "serves each font under its digested path, as its project released it" do
    FONT_FILES.each do |file, (_, _, sum)|
      font = assets.load_path.find(file)
      get "/assets/#{font.digested_path}"

      expect(response).to have_http_status(:ok), file
      expect(response.media_type).to eq("font/woff2"), file
      expect(response.body.byteslice(0, 4)).to eq("wOF2"), file
      expect(Digest::SHA256.file(font.path).hexdigest).to eq(sum), file
    end
    expect(Rails.root.glob("app/assets/fonts/*").map { |file| file.basename.to_s }).to match_array(FONT_FILES.keys)
  end
end
