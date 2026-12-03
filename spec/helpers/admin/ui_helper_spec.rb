require "rails_helper"

RSpec.describe Admin::UiHelper, type: :helper do
  describe "#external_link" do
    it "links to an https URL in a new tab without handing over the opener" do
      html = helper.external_link("Open supplier page", "https://www.fanaticanimestore.com/pre-order-x/", class: "button")
      link = Nokogiri::HTML5.fragment(html).at_css("a")

      expect(link["href"]).to eq("https://www.fanaticanimestore.com/pre-order-x/")
      expect(link["target"]).to eq("_blank")
      expect(link["rel"]).to eq("noopener noreferrer")
      expect(link["class"]).to eq("button")
    end

    it "renders plain text instead of a link for any other scheme" do
      [ "javascript:alert(1)", "data:text/html,<script>alert(1)</script>", "/admin/logout", "", nil,
        "https://www.fanaticanimestore.com/x/\njavascript:alert(1)" ].each do |url|
        fragment = Nokogiri::HTML5.fragment(helper.external_link("Open", url))

        expect(fragment.css("a")).to be_empty, "expected #{url.inspect} not to become a link"
        expect(fragment.text).to eq("Open")
      end
    end

    it "escapes the label" do
      html = helper.external_link("<script>alert(1)</script>", "https://example.com/")

      expect(html).not_to include("<script>")
    end
  end

  describe "#change_summary" do
    it "returns text that is escaped exactly once when rendered" do
      change = build(:product_change, change_type: "price_change", previous_value: { "value" => "300.00" }, new_value: { "value" => "320.00" })

      expect(helper.change_summary(change)).to eq('"300.00" → "320.00"')
      expect(helper.change_summary(change)).not_to be_html_safe
    end
  end
end
