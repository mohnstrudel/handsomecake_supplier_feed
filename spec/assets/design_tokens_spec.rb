require "rails_helper"

# The tokens every page of the admin interface is drawn from (#77, #111;
# docs/design/README.md): the colours of "Docket" on its three grounds, that
# text can be read on every surface it stands on, on each ground, that no
# colour is written outside tokens.css, and that the bridge for the pages not
# yet rebuilt only shrinks.
RSpec.describe "The design tokens" do
  VIEWS_THAT_NAME_ZINC = 0

  PALETTE = /\b(?:zinc|slate|gray|neutral|stone|red|orange|amber|yellow|lime|green|emerald|teal|cyan|sky|blue|indigo|violet|purple|fuchsia|pink|rose)-\d{2,3}\b/

  # The six colours a ground sets.
  OF_A_GROUND = {
    "cream" => { "canvas" => "#F3EAD6", "canvas-deep" => "#E7DBBF", "card" => "#FFFCF5", "subtle" => "#FAF4E7", "line" => "#E6DCC6", "line-strong" => "#7D725C" },
    "sage" => { "canvas" => "#E1EADC", "canvas-deep" => "#CEDAC7", "card" => "#FCFDF9", "subtle" => "#F0F4EC", "line" => "#DCE4D6", "line-strong" => "#6B7765" },
    "mist" => { "canvas" => "#E0E7F1", "canvas-deep" => "#CAD5E4", "card" => "#FCFDFE", "subtle" => "#EFF3F8", "line" => "#DAE1EB", "line-strong" => "#667187" }
  }.freeze

  it "holds the colours the owner chose (#111), exactly" do
    expect(design_tokens).to include(
      "--color-ink" => "#1E1A14", "--color-muted" => "#5A5347", "--color-primary" => "#0D5B66", "--color-primary-deep" => "#0C4A53",
      "--color-tape" => "#F2CE4A", "--color-ai-soft" => "#FBEBC4", "--color-success-soft" => "#E0EFD6",
      "--color-review-soft" => "#FCE6C4", "--color-error-soft" => "#FADBD4", "--color-info-soft" => "#E0E4F8"
    )
  end

  it "holds the three grounds: the six colours of each, and nothing else that differs between them" do
    expect(DesignHelpers::GROUNDS).to eq(AdminUser::GROUNDS)
    OF_A_GROUND.each { |ground, colours| colours.each { |name, value| expect(token(name, ground)).to eq(value), "#{name} on #{ground}" } }
    %w[sage mist].each { |ground| expect(ground_tokens(ground).keys).to match_array(OF_A_GROUND.fetch(ground).keys.map { |name| "--color-#{name}" }) }
    expect(stylesheet_code("tokens.css").scan(/data-ground="([a-z]+)"/).flatten).to eq(%w[sage mist])
  end

  # The discs of the choice show each ground whatever the page's own is.
  it "shows each ground in the choice by a sample of its own colour" do
    DesignHelpers::GROUNDS.each { |ground| expect(token("ground-#{ground}")).to eq(token("canvas", ground)) }
  end

  it "holds the radii, the shadow and the two families of the font" do
    expect(design_tokens).to include("--radius-card" => "0.875rem", "--radius-control" => "0.625rem")
    expect(design_tokens.fetch("--shadow-card")).to eq("0 0 0 1px rgb(40 30 10 / 0.05), 0 1px 0 rgb(40 30 10 / 0.10), 0 12px 22px -14px rgb(40 30 10 / 0.45)")
    expect(design_tokens.fetch("--font-sans")).to start_with('"Barlow", ')
    expect(design_tokens.fetch("--font-display")).to start_with('"Barlow Condensed", ')
  end

  it "writes every colour as six hexadecimal digits, so that its contrast can be computed" do
    colours = [ design_tokens, ground_tokens("sage"), ground_tokens("mist") ].flat_map { |tokens| tokens.select { |name, _| name.start_with?("--color-") }.to_a }

    expect(colours.size).to be >= 40
    expect(colours.reject { |_, value| value.match?(/\A#\h{6}\z/) }).to be_empty
  end

  # Text on the surface it stands on: 4.5:1 or better (WCAG 2, AA), on each ground.
  surfaces = %w[card subtle canvas canvas-deep]
  text_on_surface = %w[ink muted primary primary-deep success-ink review-ink error-ink info-ink ai-ink].product(surfaces) +
    # A control that is off, on a tile, a folded area or the page: never on the deep ground.
    %w[disabled].product(%w[card subtle canvas]) +
    %w[success review error info ai].map { |tone| [ "#{tone}-ink", "#{tone}-soft" ] } +
    %w[ink muted].product(%w[success-soft review-soft error-soft info-soft ai-soft accent-soft]) +
    [ %w[primary accent-soft], %w[primary-deep accent-soft], %w[ink tape], %w[muted tape], %w[ink tape-soft],
      %w[rail-text primary-deep], %w[card primary-deep], %w[card primary], %w[card ink], %w[card error-ink] ]
  text_on_surface.each do |text, surface|
    it "lets #{text} be read on #{surface}, on every ground" do
      DesignHelpers::GROUNDS.each { |ground| expect(contrast(token(text, ground), token(surface, ground))).to be >= 4.5, ground }
    end
  end

  # A mark: the border of a field or a checkbox, a bar of the chart, the focus ring. 3:1 or better (WCAG 2, 1.4.11).
  marks_on_surface = %w[line-strong ink primary].product(surfaces) + %w[chart-bar].product(%w[card subtle canvas]) +
    [ %w[primary-deep card], %w[tape primary-deep], %w[primary tape], %w[error-ink canvas-deep], %w[primary canvas-deep] ]
  marks_on_surface.uniq.each do |mark, surface|
    it "lets #{mark} be seen on #{surface}, on every ground" do
      DesignHelpers::GROUNDS.each { |ground| expect(contrast(token(mark, ground), token(surface, ground))).to be >= 3, ground }
    end
  end

  # Why they are never the only sign of anything (docs/design/README.md, "Colours").
  it "knows what cannot be told apart by its colour: the tape on a tile, and the two bars of the chart" do
    expect(contrast(token("tape"), token("card"))).to be < 3
    expect(contrast(token("chart-bar"), token("primary-deep"))).to be < 3
  end

  it "computes a contrast as WCAG does" do
    expect(contrast("#000000", "#FFFFFF")).to be_within(0.001).of(21)
    expect(contrast("#767676", "#FFFFFF")).to be_within(0.01).of(4.54)
    expect(contrast("#FFFFFF", "#FFFFFF")).to eq(1)
  end

  it "names no colour outside tokens.css: every colour is a variable" do
    [ "base.css", *DesignHelpers::COMPONENTS, "application.css" ].each do |file|
      code = stylesheet_code(file)

      expect(code.scan(/#\h{3,8}\b/)).to be_empty, "a hex colour in #{file}"
      expect(code.scan(/\b(?:rgba?|hsla?|hwb|lab|lch|oklab|oklch|color)\(/)).to be_empty, "a colour function in #{file}"
      expect(code.scan(/:\s*(?:white|black|red|gray|grey|silver|blue|green|purple|orange|yellow|pink)\b/)).to be_empty, "a named colour in #{file}"
    end
  end

  it "imports every file of the components, and no other" do
    imports = stylesheet_code("application.css").scan(/@import "\.\/([^"]+)"/).flatten

    expect(imports).to eq([ "tokens.css", "base.css", *DesignHelpers::COMPONENTS ])
    expect(DesignHelpers::STYLES.glob("**/*.css").map { |file| file.relative_path_from(DesignHelpers::STYLES).to_s }).to match_array([ "application.css", *imports ])
  end

  # `inline`: the variable stands in the class itself, so that a page not yet rebuilt follows the ground.
  it "builds the bridge from the neutrals of the tokens, by their variables" do
    steps = { 50 => "canvas", 100 => "subtle", 200 => "line", 300 => "line-strong", 400 => "muted", 500 => "muted", 600 => "muted", 700 => "ink", 800 => "ink", 900 => "ink", 950 => "ink" }

    expect(zinc_bridge).to eq(steps.to_h { |step, name| [ "--color-zinc-#{step}", "var(--color-#{name})" ] })
    expect(design_tokens.keys.grep(/zinc/)).to be_empty
  end

  # The bridge goes when no view names `zinc` (the last step of #111). A page that is
  # rebuilt names the tokens, so this number only goes down: lower it with
  # every view that is rebuilt, and never raise it.
  it "counts the views that still name zinc, which may only become fewer" do
    views = Rails.root.glob("app/views/{admin,oauth}/**/*.erb") + Rails.root.glob("app/views/layouts/admin*.erb") + Rails.root.glob("app/helpers/**/*.rb")
    still = views.select { |file| file.read.match?(/\bzinc-\d/) }.map { |file| file.relative_path_from(Rails.root).to_s }

    expect(still.size).to be <= VIEWS_THAT_NAME_ZINC, "#{still.size} files name zinc:\n#{still.sort.join("\n")}"
  end

  # Beside the bridge, no view names a colour of Tailwind's own palette (#111).
  it "finds no colour of Tailwind's own palette but zinc in any view or helper" do
    files = Rails.root.glob("app/views/{admin,oauth,layouts}/**/*.erb") + Rails.root.glob("app/helpers/**/*.rb")

    expect(files.size).to be > 100
    expect(files.select { |file| file.read.gsub(/\bzinc-\d+/, "").match?(PALETTE) }.map { |file| file.relative_path_from(Rails.root).to_s }).to eq([])
  end

  # The dashboard is rebuilt (#77, PR 2): it names the tokens, so the two
  # pairs the review of PR 1 found under 4.5:1 (zinc-400 on subtle and on
  # ai-soft) cannot occur on it.
  it "finds no zinc class, and no colour of Tailwind's own palette, in the rebuilt dashboard" do
    files = Rails.root.glob("app/views/admin/dashboard/*.erb") + [ Rails.root.join("app/helpers/admin/dashboard_helper.rb"), Rails.root.join("app/helpers/admin/chart_helper.rb"),
                                                                   Rails.root.join("app/views/admin/shared/_page_header.html.erb") ]

    expect(files.size).to be >= 14
    expect(files.select { |file| file.read.match?(PALETTE) }.map { |file| file.basename.to_s }).to eq([])
  end

  # The two lists are rebuilt (#77, PR 3): their views, their partials, the shared parts they use and the helpers
  # that word them name the tokens only.
  it "finds no colour of Tailwind's own palette in the rebuilt lists" do
    views = %w[imports/index imports/_status_bar imports/_automation imports/_stock imports/_filters imports/_list imports/_row
               products/index products/_filters products/_list products/_row products/_shop_link
               shared/_thumbnail shared/_shop_mark shared/_list_toggle shared/_pagination import_runs/_stop]
    files = views.map { |view| Rails.root.join("app/views/admin/#{view}.html.erb") } +
            %w[ui_helper filters_helper shop_links_helper].map { |helper| Rails.root.join("app/helpers/admin/#{helper}.rb") }

    expect(files.select { |file| !file.exist? }).to eq([])
    expect(files.select { |file| file.read.match?(PALETTE) }.map { |file| file.relative_path_from(Rails.root).to_s }).to eq([])
    # The tones of a row's reason are tokens too (Admin::ImportsHelper, whose older wordings are not rebuilt yet).
    expect(Admin::ImportsHelper::REASON_TONES.values.join(" ")).not_to match(PALETTE)
  end

  # The product page is rebuilt (#77, PR 4a and 4b): its head, the work area of the tab "Prepared data" with the section
  # "Shop", the stock and the successor panels, the page that confirms a write, the tabs "Supplier data" and "History",
  # the page that imports one product, and the helpers that word them.
  it "finds no colour of Tailwind's own palette in the rebuilt product page" do
    views = %w[products/_header products/_context products/_ai_row preparations/show preparations/_gallery preparations/_image
               preparations/_open_points preparations/_details preparations/_variants preparations/_variant preparations/_descriptions
               preparations/_savebar preparations/_steps preparations/_step preparations/_menu preparations/_shop_value
               preparations/_shop preparations/_push preparations/_stock preparations/_successors shop/confirm shop/_sends
               products/show products/history products/_history_entry products/new]
    files = views.map { |view| Rails.root.join("app/views/admin/#{view}.html.erb") } +
            %w[product_helper imports_helper stock_helper history_helper].map { |helper| Rails.root.join("app/helpers/admin/#{helper}.rb") }

    expect(files.select { |file| !file.exist? }).to eq([])
    expect(files.select { |file| file.read.match?(PALETTE) }.map { |file| file.relative_path_from(Rails.root).to_s }).to eq([])
  end

  # The page "Purchases" (#107) names the tokens from its first line.
  it "finds no colour of Tailwind's own palette in the page of StoreMate's purchases" do
    views = Rails.root.glob("app/views/admin/storemate_uploads/*.erb")

    expect(views.size).to eq(4)
    expect(views.select { |file| file.read.match?(PALETTE) }.map { |file| file.basename.to_s }).to eq([])
  end

  # The page "Shop inventory" (#51) names the tokens from its first line.
  it "finds no colour of Tailwind's own palette in the page of the shop's inventory" do
    # With the comparison of the older products and the vendors' page (#51, the second pull request), and the stock file's pages (the third).
    views = Rails.root.glob("app/views/admin/{shop_inventory,inventory_vendors,inventory_files}/*.erb")

    expect(views.size).to eq(17)
    expect(views.select { |file| file.read.match?(PALETTE) }.map { |file| file.basename.to_s }).to eq([])
  end

  # The further pages are rebuilt (#111, step 5): the settings, the runs, the syncs, the franchises, the connected apps, the
  # instructions for descriptions, the sign-in and the OAuth pages, with the helpers that word them.
  it "finds no colour of Tailwind's own palette in the further pages" do
    views = Rails.root.glob("app/views/admin/{settings,import_runs,sync_runs,franchises,connected_apps,description_instructions,sessions}/*.erb") +
            Rails.root.glob("app/views/oauth/authorizations/*.erb") + Rails.root.glob("app/views/layouts/admin_login.html.erb")
    helpers = %w[settings_helper runs_helper franchises_helper inventory_files_helper].map { |helper| Rails.root.join("app/helpers/admin/#{helper}.rb") }

    expect(views.size).to be >= 29
    expect((views + helpers).select { |file| file.read.match?(PALETTE) }.map { |file| file.relative_path_from(Rails.root).to_s }).to eq([])
  end

  # No view under the product's pages is left out of that list: a new partial is rebuilt from its first line.
  it "lists every view of the product's pages among the rebuilt ones" do
    views = Rails.root.glob("app/views/admin/{preparations,shop}/*.erb") + Rails.root.glob("app/views/admin/products/{show,history,new,_header,_context,_ai_row,_history_entry}.html.erb")

    expect(views.size).to be >= 26
    expect(views.select { |file| file.read.match?(PALETTE) }.map { |file| file.relative_path_from(Rails.root).to_s }).to eq([])
  end

  # A boxed note of the product page (`note`) and the word on a small picture of the supplier's gallery
  # (`gallery-thumb-flag`): a tone's soft surface with its ink, which is read on it.
  it "draws a note and the word on a small picture from a tone's soft surface and its ink" do
    code = components_code
    rules = { ".note-success" => "success", ".note-review" => "review", ".note-error" => "error", ".note-info" => "info", ".gallery-thumb-flag" => "review" }

    rules.each do |selector, tone|
      rule = code[/^\s*#{Regexp.escape(selector)}\s*\{([^}]*)\}/m, 1]
      expect(rule).to be_present, selector
      expect(rule[/background-color:\s*var\(--color-([a-z-]+)\)/, 1]).to eq("#{tone}-soft"), selector
      expect(rule[/(?<!-)color:\s*var\(--color-([a-z-]+)\)/, 1]).to eq("#{tone}-ink"), selector
      expect(contrast(token("#{tone}-ink"), token("#{tone}-soft"))).to be >= 4.5
    end
  end
end
