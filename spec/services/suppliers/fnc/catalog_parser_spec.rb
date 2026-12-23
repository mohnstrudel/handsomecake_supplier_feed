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

  # What a card says about its state (#114, part 2): the kind of listing from
  # the title's marker and the category, whether it can be bought from the
  # button. Read by code, for the catalogue walk.
  describe "what a card says about its state" do
    let(:entries) { page_one.entries + page_two.entries }

    def mutated_page
      doc = Nokogiri::HTML5(fnc_fixture("catalog_page_1.html"), max_errors: 0)
      yield doc.at_css("#product-listing-container article.card[data-entity-id='21632']")
      parse(doc.to_html).entries.find { |entry| entry.external_id == "21632" }
    end

    it "reads the kind of all 40 recorded cards, and it agrees with the title's marker" do
      expect(entries.map { |entry| entry.raw["kind"] }.tally).to eq("pre_order" => 32, "in_stock" => 8)
      entries.each do |entry|
        expect(entry.title).to start_with(entry.raw["kind"] == "pre_order" ? "【PRE-ORDER】" : "【IN-STOCK】")
      end
    end

    it "reads the three buttons the recorded pages show" do
      expect(entries.map { |entry| entry.raw["button"] }.tally).to eq("choose_options" => 33, "add_to_cart" => 6, "out_of_stock" => 1)
    end

    it "does not take the title's marker for whether the listing can be bought: the sold-out card is titled in stock" do
      sold_out = entries.find { |entry| entry.raw["button"] == "out_of_stock" }

      expect(sold_out.title).to start_with("【IN-STOCK】")
      expect(sold_out.raw["kind"]).to eq("in_stock")
    end

    it "tells no kind where the category does not confirm the marker" do
      entry = mutated_page { |card| card["data-product-category"] = "Shop All, PRODUCTS" }

      expect(entry.raw).not_to have_key("kind")
    end

    it "tells no kind where the category says the other kind" do
      entry = mutated_page { |card| card["data-product-category"] = "Shop All, Shop All/IN-STOCK" }

      expect(entry.raw).not_to have_key("kind")
    end

    it "tells no kind where the card is in both categories" do
      entry = mutated_page { |card| card["data-product-category"] = "Shop All, Shop All/Pre-Order, Shop All/IN-STOCK" }

      expect(entry.raw).not_to have_key("kind")
    end

    it "tells no kind where the title has no marker" do
      entry = mutated_page do |card|
        card.at_css(".card-title a").content = "WeArtDoing Studio Costume Party Ruri & Hiyoko"
      end

      expect(entry.raw).not_to have_key("kind")
    end

    it "tells no button where the word is another one" do
      entry = mutated_page { |card| card.at_css(".card-btn a.card-figcaption-button").content = "Notify me" }

      expect(entry.raw).not_to have_key("button")
    end

    it "tells no button where the card has none" do
      entry = mutated_page { |card| card.at_css(".card-btn").remove }

      expect(entry.raw).not_to have_key("button")
    end

    it "never reads the card's price as a state or a number of units" do
      expect(entries.flat_map { |entry| entry.raw.keys }.uniq).to match_array(%w[listed_price categories summary kind button])
    end
  end

  describe "what a page says about its place" do
    it "reads the range and the total the page states" do
      expect(page_one.stated).to have_attributes(first: 1, last: 20, total: 5767, end?: false)
      expect(page_two.stated).to have_attributes(first: 21, last: 40, total: 5767, end?: false)
    end

    it "knows the page that says it shows the last listing" do
      doc = Nokogiri::HTML5(fnc_fixture("catalog_page_2.html"), max_errors: 0)
      doc.at_css(".pagination-count").content = "Showing 5761 to 5767 of 5767"

      expect(parse(doc.to_html).stated).to have_attributes(first: 5761, last: 5767, total: 5767, end?: true)
    end

    it "states nothing where the page does not say it, or says it in other words" do
      doc = Nokogiri::HTML5(fnc_fixture("catalog_page_1.html"), max_errors: 0)
      doc.at_css(".pagination-count").content = "5767 products"
      expect(parse(doc.to_html).stated).to be_nil

      doc.at_css(".pagination-count").remove
      expect(parse(doc.to_html).stated).to be_nil
    end

    it "states nothing where the numbers cannot be a range of the total" do
      doc = Nokogiri::HTML5(fnc_fixture("catalog_page_1.html"), max_errors: 0)
      doc.at_css(".pagination-count").content = "Showing 21 to 40 of 30"

      expect(parse(doc.to_html).stated).to be_nil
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
