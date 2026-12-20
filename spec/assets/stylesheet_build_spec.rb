require "rails_helper"
require "open3"

# The stylesheet as the app serves it (#77; docs/design/README.md). The
# Tailwind binary of the bundle compiles the entry file once per run, into
# tmp/ and without the network; Propshaft then resolves what it names. What is
# checked: that the font is the app's own file, that nothing in the stylesheet
# points at another host, and that the parts the frame rests on are there.
RSpec.describe "The stylesheet", type: :request do
  def self.compiled
    @compiled ||= begin
      output = Rails.root.join("tmp/stylesheet_build_spec#{ENV['TEST_ENV_NUMBER']}/tailwind.css")
      command = [ Tailwindcss::Ruby.executable, "--input", Rails.root.join("app/assets/tailwind/application.css").to_s, "--output", output.to_s ]
      log, status = Open3.capture2e(*command, chdir: Rails.root.to_s)
      raise "tailwindcss failed:\n#{log}" unless status.success?

      output.read
    end
  end

  # Without its comments: the banner of Tailwind names its website.
  let(:css) { self.class.compiled.gsub(%r{/\*.*?\*/}m, "") }
  let(:assets) { Rails.application.assets }
  # The stylesheet as Propshaft hands it out: asset URLs resolved to their digested paths.
  let(:served) do
    stylesheet = Propshaft::Asset.new(Rails.root.join("app/assets/builds/tailwind.css"), logical_path: "tailwind.css", load_path: assets.load_path)
    Propshaft::Compiler::CssAssetUrls.new(assets).compile(stylesheet, css)
  end

  it "declares Inter from the app's own file, and shows the system font until it is there" do
    faces = css.scan(/@font-face\s*\{[^}]*\}/)

    expect(faces.size).to eq(1)
    expect(faces.first).to match(/font-family:\s*"?Inter"?;/).and include("font-display: swap", "font-weight: 100 900")
    expect(faces.first).to match(%r{src:\s*url\(["']?/InterVariable\.woff2["']?\)\s*format\("woff2"\)})

    font = assets.load_path.find("InterVariable.woff2")
    expect(font).to be_present
    expect(served).to include(%(url("/assets/#{font.digested_path}")))
    expect(served).not_to include("url(/InterVariable.woff2)", 'url("/InterVariable.woff2")')
  end

  it "points at no other host and imports nothing at run time" do
    # Arrays, so that a failure shows what was found and not the stylesheet.
    expect(css.scan(%r{https?:[^\s"')]*}i)).to be_empty
    expect(css.scan(%r{url\(\s*["']?//[^)]*})).to be_empty
    expect(css.scan(/@import[^;]*/)).to be_empty
    # Every URL of the stylesheet is the font's.
    expect(css.scan(/url\(([^)]*)\)/).flatten.map { |url| url.delete(%("')) }.uniq).to eq([ "/InterVariable.woff2" ])
  end

  it "holds the tokens as custom properties" do
    design_tokens.each do |name, value|
      expect(css.match?(/#{Regexp.escape(name)}:\s*#{Regexp.escape(value)}/i)).to be(true), "#{name} is missing or has another value"
    end
  end

  it "holds the components and the two states of the frame" do
    classes = %w[btn btn-primary btn-secondary btn-danger btn-ghost btn-sm card card-title card-link field field-sm field-label page-title
                 flash flash-notice flash-alert nav-item skip-link avatar] + %w[success review error info ai neutral].map { |tone| "badge-#{tone}" }

    expect(classes.reject { |name| css.match?(/\.#{name}[\s,:{>]/) }).to be_empty
    expect(css.scan(/\[data-(?:sidebar|drawer)="?[a-z]+"?\]/).uniq).to contain_exactly('[data-sidebar="collapsed"]', '[data-drawer="open"]')
  end

  # The dashboard (#77, PR 2; docs/design/README.md, "Components").
  it "holds the components of the dashboard" do
    classes = %w[pill status-line status-dot status-dot-good status-dot-warn status-dot-bad stat stat-info stat-review stat-error stat-success
                 stat-icon stat-label stat-value list-row icon-tile segmented segmented-item meter meter-full disclosure
                 chart-plot chart-grid chart-label chart-label-today chart-bar chart-bar-today chart-gap chart-day] +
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
    expect(css).to match(/@container product-list \(width < 56rem\)/).and match(/@container product-list \(width >= 36rem\)/)
    expect(declarations('[data-list="grid"] .product-list .thumb').join).to include("width: 100%;", "aspect-ratio: 3 / 4;")
    expect(declarations(".thumb").join).to include("width: 3.75rem;", "height: 5rem;", "flex: none;")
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
    expect(css).to match(%r{@container product-list (?:\(width < 56rem\)|not \(min-width: ?56rem\))\s*\{\s*\.\\@max-\\\[56rem\\\]\\/product-list\\:hidden\s*\{\s*display: ?none;?\s*\}})
    rows = Rails.root.glob("app/views/admin/{imports,products}/_row.html.erb")
    expect(rows.size).to eq(2)
    expect(rows.select { |file| file.read.match?(/\bmin-w-/) }).to eq([])
  end

  it "marks the current tab, a filter's chip and the pressed button of a switch by their state, in colours that can be read" do
    expect(declarations('.tab[aria-current="true"]').join).to include("background-color: var(--color-ai-soft);", "color: var(--color-ai-ink);")
    expect(declarations(".chip").join).to include("background-color: var(--color-ai-soft);", "color: var(--color-ai-ink);")
    expect(declarations(".tab").join).to include("color: var(--color-muted);")
    expect(declarations('.segmented-item[aria-pressed="true"]')).to eq(declarations('.segmented-item[aria-current="true"]'))
    expect(contrast(token("ai-ink"), token("ai-soft"))).to be >= 4.5
    expect(contrast(token("muted"), token("card"))).to be >= 4.5
  end

  it "dims a list while it loads, by the attribute Turbo sets and not by aria-busy" do
    expect(declarations("turbo-frame[busy]").join).to include("opacity: 0.6;")
  end

  # Owner, decision S: the dashboard's four key figures in two compact columns on a phone.
  it "draws a key figure compact below 640 px, the tile above the label and the number at 28 px" do
    block = css[/@media \(width < 40rem\)\s*\{\s*\.stat\s*\{.*?\n  \}/m]

    expect(block).to be_present
    expect(block).to include("flex-direction: column;", "font-size: 1.75rem;")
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

  # A key figure's icon is white (the card's colour) on the tile its tone
  # names, and its text stands on the tone's tint.
  it "draws each key figure's white icon on a tile it can be seen on, and its text on a tint it can be read on" do
    tones = %w[info review error success].to_h do |tone|
      rule = declarations(".stat-#{tone}").join(" ")
      [ tone, [ rule[/--stat-tile: var\(--color-([a-z-]+)\)/, 1], rule[/--stat-tint: var\(--color-([a-z-]+)\)/, 1] ] ]
    end

    expect(tones).to eq("info" => %w[info-strong info-soft], "review" => %w[review-solid review-soft], "error" => %w[error-strong error-soft],
                        "success" => %w[success-solid success-soft])
    tones.each_value do |tile, tint|
      expect(contrast(token("card"), token(tile))).to be >= 3
      expect(contrast(token("ink"), token(tint))).to be >= 4.5
      expect(contrast(token("muted"), token(tint))).to be >= 4.5
    end
    expect(declarations(".stat-icon").join).to include("background-color: var(--stat-tile);", "color: var(--color-card);")
    expect(declarations(".stat").join).to include("background-color: var(--stat-tint);", "color: var(--color-ink);")
  end

  it "draws the chart's bars in two tones of one colour, and its text never in a bar's colour" do
    expect(declarations(".chart-bar").join).to include("fill: var(--color-ai-mid);")
    expect(declarations(".chart-bar-today")).to eq([ "fill: var(--color-primary);" ])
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
    %w[.meter-full::-webkit-progress-value .meter-full::-moz-progress-bar].each { |selector| expect(declarations(selector)).to eq([ "background-color: var(--color-error-strong);" ]) }
    expect(declarations(".meter").join).to match(/appearance: none;/)
  end

  it "marks the current item of a switch by its state, in the primary colour with white text" do
    expect(declarations('.segmented-item[aria-current="true"]')).to eq([ "background-color: var(--color-primary); color: var(--color-card);" ])
  end

  # A rule of the compiled stylesheet whose selector list holds this selector: its declarations.
  def declarations(selector)
    css.scan(/(?:^|\})\s*([^{}@]+)\{([^{}]*)\}/).filter_map { |selectors, block| block.squish if selectors.split(",").map(&:squish).include?(selector) }
  end

  # The plan of #77: "No confirmation becomes violet."
  it "draws the danger key in the error colour, never in the primary one" do
    own = css.scan(/(?:^|\})\s*\.btn-danger\s*\{([^{}]*)\}/).flatten.map(&:squish)

    expect(own).to eq([ "--key-face: var(--color-error-ink); --key-edge: var(--color-error-deep);" ])
    # After the rule it shares with the primary key, so that it is the one that holds.
    expect(css.index(/\.btn-danger\s*\{/)).to be > css.index(/\.btn-primary,\s*\.btn-danger\s*\{/)
    expect(token("error-ink")).not_to eq(token("primary"))
    expect(token("error-deep")).not_to eq(token("primary-deep"))
    expect(contrast("#FFFFFF", token("error-ink"))).to be >= 4.5
    expect(contrast("#FFFFFF", token("primary"))).to be >= 4.5
  end

  it "shows a form that is being sent on its buttons, and leaves a form Turbo only reads with alone" do
    faded = declarations("form[data-sending] .btn")

    expect(faded.size).to eq(1)
    expect(faded.first).to include("opacity: 0.55;", "cursor: not-allowed;", "transform: none;", "box-shadow: none;")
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
    expect(css.scan(/^\s*:focus-visible\s*\{[^}]*\}/).map(&:squish)).to eq([ ":focus-visible { outline: 2px solid var(--color-primary); outline-offset: 2px; }" ])
  end

  it "serves the font under its digested path" do
    font = assets.load_path.find("InterVariable.woff2")

    get "/assets/#{font.digested_path}"

    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq("font/woff2")
    expect(response.body.byteslice(0, 4)).to eq("wOF2")
    # The file its project released (Inter 4.1, docs/design/LICENSES.md), unchanged.
    expect(Digest::SHA256.file(font.path).hexdigest).to eq("693b77d4f32ee9b8bfc995589b5fad5e99adf2832738661f5402f9978429a8e3")
  end
end
