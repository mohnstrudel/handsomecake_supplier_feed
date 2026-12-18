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

  it "switches every transition and movement off for people who asked for less motion" do
    block = css[/@media \(prefers-reduced-motion:\s*reduce\)\s*\{(.*?\n)\}/m, 1]

    expect(block).to be_present
    expect(block).to match(/transition:\s*none\s*!important/).and match(/animation:\s*none\s*!important/).and match(/transform:\s*none\s*!important/)
    expect(block).to include(".btn", ".card-link")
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
