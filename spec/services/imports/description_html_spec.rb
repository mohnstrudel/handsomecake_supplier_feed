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

  describe "what the letters of the variants stand for (#117)" do
    let(:versions) { [ %w[A Tokomaki], [ "B", "Sufolaki <the younger> & co" ], [ "Combo", "A and B" ] ] }

    it "is a list of its own after the features, one line per label, every text escaped" do
      expect(described_class.render(copy, versions: versions)).to eq(<<~HTML.strip)
        <h3>Fire &amp; Thorns</h3>
        <p>Messmer rises &lt;tall&gt; over the base.</p>
        <h4>Features</h4>
        <ul>
          <li>LED flame</li>
          <li>Two heads</li>
        </ul>
        <h4>Versions</h4>
        <ul>
          <li>A: Tokomaki</li>
          <li>B: Sufolaki &lt;the younger&gt; &amp; co</li>
          <li>Combo: A and B</li>
        </ul>
      HTML
    end

    it "follows the paragraph where there are no features, under the heading of the language" do
      expect(described_class.render(copy.merge("features" => []), language: "de", versions: [ %w[A Tokomaki] ])).to eq(
        "<h3>Fire &amp; Thorns</h3>\n<p>Messmer rises &lt;tall&gt; over the base.</p>\n<h4>Versionen</h4>\n<ul>\n  <li>A: Tokomaki</li>\n</ul>"
      )
      expect(described_class.render(copy, language: "fr", versions: versions)).to include("<h4>Versions</h4>")
      expect(described_class.render(copy, language: "it", versions: versions)).to include("<h4>Versions</h4>")
    end

    it "lets no markup of a label or a line through, and writes each on one line" do
      html = described_class.render(copy, versions: [ [ "<b>A</b>", "<script>alert(1)</script>" ], [ "B", "two\nlines" ] ])

      expect(html).not_to match(/<script|<b>/)
      expect(html).to include("<li>&lt;b&gt;A&lt;/b&gt;: &lt;script&gt;alert(1)&lt;/script&gt;</li>", "<li>B: two lines</li>")
    end

    it "has no list without a line, and leaves a line without a label or a text out" do
      expect(described_class.render(copy, versions: [])).to eq(described_class.render(copy))
      expect(described_class.render(copy, versions: [ [ "A", " " ], [ "", "Tokomaki" ], [ nil, nil ] ])).to eq(described_class.render(copy))
      expect(described_class.render(copy, versions: [ [ "A", nil ], %w[B Sufolaki] ])).to end_with("<h4>Versions</h4>\n<ul>\n  <li>B: Sufolaki</li>\n</ul>")
    end

    it "is no description by itself: nothing without a paragraph" do
      expect(described_class.render({ "heading" => "Only a heading" }, versions: versions)).to be_nil
    end
  end

  it "renders nothing without a paragraph" do
    expect(described_class.render({ "heading" => "Only a heading" })).to be_nil
    expect(described_class.render(nil)).to be_nil
  end
end
