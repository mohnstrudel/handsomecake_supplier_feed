require "rails_helper"

# The icons of the admin interface (#77; docs/design/README.md): decoration
# that screen readers skip, drawn from a constant of the code and from nothing
# else.
RSpec.describe Admin::IconHelper, type: :helper do
  def svg(html) = Nokogiri::HTML5.fragment(html).at_css("svg")

  it "renders a known icon inline, hidden from screen readers, in the colour of the text" do
    html = helper.icon("house", class: "size-5")
    icon = svg(html)

    expect(html).to be_html_safe
    expect(icon.to_h).to include(
      "viewBox" => "0 0 24 24", "fill" => "none", "stroke" => "currentColor", "stroke-width" => "1.75", "stroke-linecap" => "round",
      "stroke-linejoin" => "round", "aria-hidden" => "true", "focusable" => "false", "class" => "size-5"
    )
    expect(icon.css("path").size).to eq(2)
    expect(icon.text).to eq("")
  end

  it "takes the name as a symbol too, and escapes an attribute it is given" do
    expect(svg(helper.icon(:check)).css("path").size).to eq(1)
    expect(helper.icon("check", class: %("><script>alert(1)</script>))).not_to include("<script>")
  end

  it "raises for a name it does not know, so that a typo fails a spec and not a page" do
    expect { helper.icon("hose") }.to raise_error(ArgumentError, /No icon named "hose"/)
    expect { helper.icon(nil) }.to raise_error(ArgumentError)
  end

  it "holds shapes and nothing else: no script, no style, no reference" do
    described_class::ICONS.each do |name, shapes|
      fragment = Nokogiri::XML::DocumentFragment.parse(shapes)

      expect(fragment.errors).to be_empty, name
      expect(fragment.children.map(&:name) - %w[path circle rect line polyline polygon ellipse]).to be_empty, name
      expect(fragment.css("*").flat_map { |node| node.attributes.keys } - %w[d cx cy r rx ry x y x1 x2 y1 y2 width height points]).to be_empty, name
      expect(shapes).not_to match(/script|style|href|url\(|javascript|<!|&/i), name
    end
    expect(described_class::ICONS).to be_frozen
    expect(described_class::ICONS.keys).to eq(described_class::ICONS.keys.sort)
  end

  # A name is a literal where the icon is drawn, so that this can be read off the sources.
  it "finds every icon a view or a helper names" do
    sources = Rails.root.glob("app/views/**/*.erb") + Rails.root.glob("app/helpers/**/*.rb")
    named = sources.flat_map { |file| file.read.scan(/\bicon[ (]\s*["':]([a-z0-9-]+)["']?/).flatten }
    listed = sources.flat_map { |file| file.read.scan(/\bicon:\s*"([a-z0-9-]+)"/).flatten }

    expect(named).not_to be_empty
    expect((named + listed).uniq - described_class::ICONS.keys).to be_empty
  end
end
