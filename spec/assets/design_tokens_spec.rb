require "rails_helper"

# The tokens every page of the admin interface is drawn from (#77;
# docs/design/README.md): the colours of the owner's brief, that text can be
# read on the surface it stands on, that no colour is written outside
# tokens.css, and that the bridge for the pages not yet rebuilt only shrinks.
RSpec.describe "The design tokens" do
  VIEWS_THAT_NAME_ZINC = 45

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
    # The bridge: where the pages not yet rebuilt write text today.
    %w[zinc-400 card], %w[zinc-500 card], %w[zinc-600 card], %w[zinc-700 card], %w[zinc-800 card], %w[zinc-900 card], %w[zinc-950 card],
    %w[zinc-500 canvas], %w[zinc-600 canvas], %w[zinc-700 canvas], %w[zinc-800 canvas], %w[zinc-900 canvas]
  ]
  text_on_surface.each do |text, surface|
    it "lets #{text} be read on #{surface}" do
      expect(contrast(token(text), token(surface))).to be >= 4.5
    end
  end

  it "computes a contrast as WCAG does" do
    expect(contrast("#000000", "#FFFFFF")).to be_within(0.001).of(21)
    expect(contrast("#767676", "#FFFFFF")).to be_within(0.01).of(4.54)
    expect(contrast("#FFFFFF", "#FFFFFF")).to eq(1)
  end

  it "names no colour outside tokens.css: every colour is a variable" do
    %w[base.css components.css application.css].each do |file|
      code = stylesheet_code(file)

      expect(code.scan(/#\h{3,8}\b/)).to be_empty, "a hex colour in #{file}"
      expect(code.scan(/\b(?:rgba?|hsla?|hwb|lab|lch|oklab|oklch|color)\(/)).to be_empty, "a colour function in #{file}"
      expect(code.scan(/:\s*(?:white|black|red|gray|grey|silver|blue|green|purple|orange|yellow|pink)\b/)).to be_empty, "a named colour in #{file}"
    end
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
end
