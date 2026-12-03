require "rails_helper"

RSpec.describe Suppliers::Fnc::CatalogParser do
  let(:supplier) { create(:fnc_supplier) }
  let(:adapter) { supplier.adapter_instance }
  let(:page_one) { adapter.parse_catalog_page(fnc_fixture("catalog_page_1.html"), url: FncHelpers::FNC_CATALOG_URL) }
  let(:page_two) { adapter.parse_catalog_page(fnc_fixture("catalog_page_2.html"), url: "#{FncHelpers::FNC_CATALOG_URL}&page=2") }

  def parse(html, url: FncHelpers::FNC_CATALOG_URL)
    adapter.parse_catalog_page(html, url: url)
  end

  describe "the real newest-first catalog page" do
    it "lists every product card in page order with its stable supplier ID" do
      expect(page_one.entries.size).to eq(20)
      expect(page_one.entries.map(&:external_id)).to eq(
        %w[21632 21630 21629 21628 21627 21626 21625 21624 21623 21621 21620 21619 21618 21617 21616 21615 21614 21612 21611 21610]
      )
      expect(page_one.entries.map(&:position)).to eq((0..19).to_a)
    end

    it "extracts title, canonical product URL and thumbnail of a card" do
      entry = page_one.entries.first

      expect(entry.external_id).to eq("21632")
      expect(entry.identity).to eq("21632")
      expect(entry.title).to eq("【PRE-ORDER】WeArtDoing Studio Costume Party Ruri & Hiyoko")
      expect(entry.url).to eq(fnc_url("ruri"))
      expect(entry.thumbnail_url).to start_with("https://cdn11.bigcommerce.com/").and include("/products/21632/")
    end

    it "keeps the card price only as raw catalog data, because it is the deposit of a pre-order" do
      entry = page_one.entries.first

      expect(entry.raw["listed_price"]).to eq("$89.00")
      expect(entry.to_h.keys).not_to include(:full_price, :price)
    end

    it "only yields URLs that are product pages of the supplier" do
      urls = (page_one.entries + page_two.entries).map(&:url)

      expect(urls).to all(match(%r{\Ahttps://www\.fanaticanimestore\.com/[a-z0-9\-_%]+/\z}i))
      expect(urls.uniq.size).to eq(40)
    end
  end

  describe "pagination" do
    it "follows the page's own rel=next link" do
      expect(page_one.page_number).to eq(1)
      expect(page_one.sort).to eq("newest")
      expect(page_one.next_page_url).to eq("https://www.fanaticanimestore.com/shop-all/?sort=newest&page=2")
    end

    it "reads the following page the same way, without overlap" do
      expect(page_two.page_number).to eq(2)
      expect(page_two.next_page_url).to eq("https://www.fanaticanimestore.com/shop-all/?sort=newest&page=3")
      expect(page_two.entries.map(&:external_id) & page_one.entries.map(&:external_id)).to be_empty
    end

    it "does not guess a next page when the page offers none" do
      html = fnc_fixture("catalog_page_1.html")
      doc = Nokogiri::HTML5(html, max_errors: 0)
      doc.css("link[rel='next'], .pagination-item--next").each(&:remove)

      expect(parse(doc.to_html).next_page_url).to be_nil
    end

    it "ignores a next link that leaves the catalog" do
      doc = Nokogiri::HTML5(fnc_fixture("catalog_page_1.html"), max_errors: 0)
      doc.css(".pagination-item--next").each(&:remove)
      doc.at_css("link[rel='next']")["href"] = "https://evil.example.com/shop-all/?sort=newest&page=2"

      expect(parse(doc.to_html).next_page_url).to be_nil
    end

    it "resolves a relative next link against the page URL" do
      doc = Nokogiri::HTML5(fnc_fixture("catalog_page_1.html"), max_errors: 0)
      doc.at_css("link[rel='next']")["href"] = "/shop-all/?sort=newest&page=2"

      expect(parse(doc.to_html).next_page_url).to eq("https://www.fanaticanimestore.com/shop-all/?sort=newest&page=2")
    end
  end

  describe "defensive parsing" do
    it "lists a product once even when its card is rendered twice" do
      doc = Nokogiri::HTML5(fnc_fixture("catalog_page_1.html"), max_errors: 0)
      card = doc.at_css("#product-listing-container article.card[data-entity-id]")
      card.add_next_sibling(card.dup)

      page = parse(doc.to_html)
      expect(page.entries.size).to eq(20)
      expect(page.entries.map(&:position)).to eq((0..19).to_a)
    end

    it "raises EmptyCatalogError when the listing contains no products" do
      doc = Nokogiri::HTML5(fnc_fixture("catalog_page_1.html"), max_errors: 0)
      doc.css("#product-listing-container article.card").each(&:remove)

      expect { parse(doc.to_html) }.to raise_error(Suppliers::EmptyCatalogError, /lists no products/)
    end

    it "raises ParseError for a page that is not a catalog at all" do
      expect { parse("<html><body><h1>Down for maintenance</h1></body></html>") }
        .to raise_error(Suppliers::ParseError, /not recognised/)
      expect { parse("") }.to raise_error(Suppliers::ParseError)
    end

    it "raises ParseError when most cards cannot be identified" do
      doc = Nokogiri::HTML5(fnc_fixture("catalog_page_1.html"), max_errors: 0)
      doc.css("#product-listing-container article.card a[href]").each { |link| link["href"] = "https://elsewhere.example.com/x/" }

      expect { parse(doc.to_html) }.to raise_error(Suppliers::ParseError, /could be identified/)
    end

    it "treats an empty catalog as a ParseError subclass so callers can handle both" do
      expect(Suppliers::EmptyCatalogError.ancestors).to include(Suppliers::ParseError)
    end
  end
end
