require "rails_helper"

# The tokens every page of the admin interface is drawn from (#77;
# docs/design/README.md): the colours of the owner's brief, that text can be
# read on the surface it stands on, that no colour is written outside
# tokens.css, and that the bridge for the pages not yet rebuilt only shrinks.
RSpec.describe "The design tokens" do
  VIEWS_THAT_NAME_ZINC = 19

  it "holds the ten colours of the brief, exactly" do
    expect(design_tokens).to include(
      "--color-canvas" => "#F7F8FC", "--color-card" => "#FFFFFF", "--color-ink" => "#22243A", "--color-muted" => "#596176",
      "--color-primary" => "#5946C8", "--color-ai-soft" => "#EEE9FF", "--color-success-soft" => "#DDF6EA",
      "--color-review-soft" => "#FFEBD9", "--color-error-soft" => "#FDE4E7", "--color-info-soft" => "#E3EFFF"
    )
  end

  it "holds the radii, the shadow and the font of the brief" do
    expect(design_tokens).to include("--radius-card" => "1rem", "--radius-control" => "0.625rem")
    expect(design_tokens.fetch("--shadow-card")).to eq("0 2px 4px rgb(34 36 58 / 0.04), 0 8px 24px rgb(34 36 58 / 0.05)")
    expect(design_tokens.fetch("--font-sans")).to start_with('"Inter", ')
  end

  it "writes every colour as six hexadecimal digits, so that its contrast can be computed" do
    colours = design_tokens.select { |name, _| name.start_with?("--color-") }

    expect(colours.size).to be >= 30
    expect(colours.reject { |_, value| value.match?(/\A#\h{6}\z/) }).to be_empty
  end

  # Text on the surface it stands on: 4.5:1 or better (WCAG 2, AA).
  text_on_surface = [
    %w[ink canvas], %w[ink card], %w[ink subtle], %w[muted canvas], %w[muted card], %w[muted subtle],
    %w[card primary], %w[card error-ink], %w[primary card], %w[primary ai-soft],
    %w[ai-ink ai-soft], %w[success-ink success-soft], %w[review-ink review-soft], %w[error-ink error-soft], %w[info-ink info-soft],
    %w[ai-ink card], %w[success-ink card], %w[review-ink card], %w[error-ink card], %w[info-ink card],
    # A row of a list turns subtle under the pointer: what stands in it in a tone's colour, a reason of
    # Shop import or a word of the shop, is read there too (#77, PR 3).
    %w[review-ink subtle], %w[error-ink subtle], %w[info-ink subtle], %w[ai-ink subtle], %w[success-ink subtle],
    # The dashboard's tinted key figures: the label and the number are ink, a note is muted.
    %w[ink info-soft], %w[ink review-soft], %w[ink error-soft], %w[ink success-soft],
    %w[muted info-soft], %w[muted review-soft], %w[muted error-soft], %w[muted success-soft],
    # The cards above a product's title (#77, PR 4): the label is ink, the line muted, the tab primary.
    %w[ink ai-soft], %w[muted ai-soft],
    # The bridge: where the pages not yet rebuilt write text today.
    %w[zinc-400 card], %w[zinc-500 card], %w[zinc-600 card], %w[zinc-700 card], %w[zinc-800 card], %w[zinc-900 card], %w[zinc-950 card],
    %w[zinc-500 canvas], %w[zinc-600 canvas], %w[zinc-700 canvas], %w[zinc-800 canvas], %w[zinc-900 canvas]
  ]
  text_on_surface.each do |text, surface|
    it "lets #{text} be read on #{surface}" do
      expect(contrast(token(text), token(surface))).to be >= 4.5
    end
  end

  # A white icon on its tile, and a mark of a chart on the card: 3:1 or
  # better (WCAG 2, 1.4.11). The `-strong` orange and green are too light
  # for a white icon (2.5 and 2.6), which is why the key figures of the
  # dashboard take the `-solid` ones (owner, 2026-12-18, decision O).
  marks_on_surface = [
    %w[card info-strong], %w[card review-solid], %w[card error-strong], %w[card success-solid],
    %w[ai-mid card], %w[primary card], %w[success-solid card], %w[review-solid card], %w[error-ink card],
    # The marks of the product's cards: a white check on the violet and on the green.
    %w[card ai-strong]
  ]
  marks_on_surface.each do |mark, surface|
    it "lets #{mark} be seen on #{surface}" do
      expect(contrast(token(mark), token(surface))).to be >= 3
    end
  end

  it "knows why the key figures do not take the -strong orange and green: a white icon is lost on them" do
    expect(contrast(token("card"), token("review-strong"))).to be < 3
    expect(contrast(token("card"), token("success-strong"))).to be < 3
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

  it "builds the bridge from the neutrals of the tokens" do
    expect(design_tokens).to include(
      "--color-zinc-50" => token("canvas"), "--color-zinc-100" => token("subtle"), "--color-zinc-200" => token("line"),
      "--color-zinc-300" => token("line-strong"), "--color-zinc-500" => token("muted"), "--color-zinc-600" => token("muted"),
      "--color-zinc-900" => token("ink")
    )
  end

  # The bridge goes when no view names `zinc` (PR 4 of #77). A page that is
  # rebuilt names the tokens, so this number only goes down: lower it with
  # every view that is rebuilt, and never raise it.
  it "counts the views that still name zinc, which may only become fewer" do
    views = Rails.root.glob("app/views/{admin,oauth}/**/*.erb") + Rails.root.glob("app/views/layouts/admin*.erb") + Rails.root.glob("app/helpers/**/*.rb")
    still = views.select { |file| file.read.match?(/\bzinc-\d/) }.map { |file| file.relative_path_from(Rails.root).to_s }

    expect(still.size).to be <= VIEWS_THAT_NAME_ZINC, "#{still.size} files name zinc:\n#{still.sort.join("\n")}"
  end

  # The dashboard is rebuilt (#77, PR 2): it names the tokens, so the two
  # pairs the review of PR 1 found under 4.5:1 (zinc-400 on subtle and on
  # ai-soft) cannot occur on it.
  it "finds no zinc class, and no colour of Tailwind's own palette, in the rebuilt dashboard" do
    files = Rails.root.glob("app/views/admin/dashboard/*.erb") + [ Rails.root.join("app/helpers/admin/dashboard_helper.rb"), Rails.root.join("app/helpers/admin/chart_helper.rb"),
                                                                   Rails.root.join("app/views/admin/shared/_page_header.html.erb") ]
    palette = /\b(?:zinc|slate|gray|neutral|stone|red|orange|amber|yellow|lime|green|emerald|teal|cyan|sky|blue|indigo|violet|purple|fuchsia|pink|rose)-\d{2,3}\b/

    expect(files.size).to be >= 14
    expect(files.select { |file| file.read.match?(palette) }.map { |file| file.basename.to_s }).to eq([])
  end

  # The two lists are rebuilt (#77, PR 3): their views, their partials, the shared parts they use and the helpers
  # that word them name the tokens only.
  it "finds no colour of Tailwind's own palette in the rebuilt lists" do
    views = %w[imports/index imports/_status_bar imports/_automation imports/_stock imports/_filters imports/_list imports/_row
               products/index products/_filters products/_list products/_row products/_shop_link
               shared/_thumbnail shared/_shop_mark shared/_list_toggle shared/_pagination import_runs/_stop]
    files = views.map { |view| Rails.root.join("app/views/admin/#{view}.html.erb") } +
            %w[ui_helper filters_helper shop_links_helper].map { |helper| Rails.root.join("app/helpers/admin/#{helper}.rb") }
    palette = /\b(?:zinc|slate|gray|neutral|stone|red|orange|amber|yellow|lime|green|emerald|teal|cyan|sky|blue|indigo|violet|purple|fuchsia|pink|rose)-\d{2,3}\b/

    expect(files.select { |file| !file.exist? }).to eq([])
    expect(files.select { |file| file.read.match?(palette) }.map { |file| file.relative_path_from(Rails.root).to_s }).to eq([])
    # The tones of a row's reason are tokens too (Admin::ImportsHelper, whose older wordings are not rebuilt yet).
    expect(Admin::ImportsHelper::REASON_TONES.values.join(" ")).not_to match(palette)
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
    palette = /\b(?:zinc|slate|gray|neutral|stone|red|orange|amber|yellow|lime|green|emerald|teal|cyan|sky|blue|indigo|violet|purple|fuchsia|pink|rose)-\d{2,3}\b/

    expect(files.select { |file| !file.exist? }).to eq([])
    expect(files.select { |file| file.read.match?(palette) }.map { |file| file.relative_path_from(Rails.root).to_s }).to eq([])
  end

  # The page "Purchases" (#107) names the tokens from its first line.
  it "finds no colour of Tailwind's own palette in the page of StoreMate's purchases" do
    palette = /\b(?:zinc|slate|gray|neutral|stone|red|orange|amber|yellow|lime|green|emerald|teal|cyan|sky|blue|indigo|violet|purple|fuchsia|pink|rose)-\d{2,3}\b/
    views = Rails.root.glob("app/views/admin/storemate_uploads/*.erb")

    expect(views.size).to eq(4)
    expect(views.select { |file| file.read.match?(palette) }.map { |file| file.basename.to_s }).to eq([])
  end

  # The page "Shop inventory" (#51) names the tokens from its first line.
  it "finds no colour of Tailwind's own palette in the page of the shop's inventory" do
    palette = /\b(?:zinc|slate|gray|neutral|stone|red|orange|amber|yellow|lime|green|emerald|teal|cyan|sky|blue|indigo|violet|purple|fuchsia|pink|rose)-\d{2,3}\b/
    # With the comparison of the older products and the vendors' page (#51, the second pull request), and the stock file's pages (the third).
    views = Rails.root.glob("app/views/admin/{shop_inventory,inventory_vendors,inventory_files}/*.erb")

    expect(views.size).to eq(17)
    expect(views.select { |file| file.read.match?(palette) }.map { |file| file.basename.to_s }).to eq([])
  end

  # No view under the product's pages is left out of that list: a new partial is rebuilt from its first line.
  it "lists every view of the product's pages among the rebuilt ones" do
    palette = /\b(?:zinc|slate|gray|neutral|stone|red|orange|amber|yellow|lime|green|emerald|teal|cyan|sky|blue|indigo|violet|purple|fuchsia|pink|rose)-\d{2,3}\b/
    views = Rails.root.glob("app/views/admin/{preparations,shop}/*.erb") + Rails.root.glob("app/views/admin/products/{show,history,new,_header,_context,_ai_row,_history_entry}.html.erb")

    expect(views.size).to be >= 26
    expect(views.select { |file| file.read.match?(palette) }.map { |file| file.relative_path_from(Rails.root).to_s }).to eq([])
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
