require "rails_helper"

RSpec.describe Imports::DescriptionHtml do
  let(:copy) { { "heading" => "Fire & Thorns", "paragraph" => "Messmer rises <tall> over the base.", "features" => [ "LED flame", "Two heads" ] } }

  it "renders heading, paragraph and features, escaping every text" do
    expect(described_class.render(copy)).to eq(<<~HTML.strip)
      <h3>Fire &amp; Thorns</h3>
      <p>Messmer rises &lt;tall&gt; over the base.</p>
      <h4>Features</h4>
      <ul>
        <li>LED flame</li>
        <li>Two heads</li>
      </ul>
    HTML
  end

  it "has no features section without features" do
    html = described_class.render(copy.merge("features" => [ " " ]))

    expect(html).to eq("<h3>Fire &amp; Thorns</h3>\n<p>Messmer rises &lt;tall&gt; over the base.</p>")
  end

  it "names the features section in the language of the text" do
    expect(described_class.render(copy, language: "de")).to include("<h4>Besonderheiten</h4>")
    expect(described_class.render(copy, language: "fr")).to include("<h4>Caractéristiques</h4>")
  end

  it "lets no markup through" do
    html = described_class.render({ "heading" => "<script>alert(1)</script>", "paragraph" => %(<img src=x onerror="alert(1)">), "features" => [ "<b>bold</b>" ] })

    expect(html).not_to match(/<script|<img|<b>/)
  end

  it "renders nothing without a paragraph" do
    expect(described_class.render({ "heading" => "Only a heading" })).to be_nil
    expect(described_class.render(nil)).to be_nil
  end
end
