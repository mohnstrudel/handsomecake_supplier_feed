require "rails_helper"

RSpec.describe Suppliers::Fnc::ProductParser do
  describe "product identity" do
    it "reads the supplier's numeric product ID from every real page" do
      FncHelpers::FNC_PRODUCTS.each do |name, facts|
        data = parse_fnc_product(name)

        expect(data.external_id).to eq(facts[:id])
        expect(data.canonical_url).to eq(facts[:url])
      end
    end

    it "warns instead of guessing when the page carries no product ID" do
      html = mutated_fnc_html("messmer") do |doc|
        doc.css("[data-entity-id], [data-product-id]").each do |node|
          %w[data-entity-id data-product-id].each { |name| node[name] = "" if node.key?(name) }
        end
        doc.css("input[name='product_id']").each { |input| input["value"] = "" }
        erase_fnc_text(doc, "21577")
      end
      data = parse_fnc_html(html, "messmer")

      expect(data.external_id).to be_nil
      expect(data.warnings.map(&:code)).to include("external_id_missing")
    end

    it "refuses a page that is not a product page" do
      source = Suppliers::ProductSource.new(url: fnc_url("messmer"), body: fnc_fixture("catalog_page_1.html"))

      expect { described_class.new(source).call }.to raise_error(Suppliers::NotAProductPageError)
    end
  end

  describe "variants" do
    context "with a product sold in two scales (Yagami Light)" do
      let(:data) { parse_fnc_product("yagami") }

      it "creates one variant per scale with its own prices" do
        expect(data.variants.map(&:name)).to eq([ "1:6", "1:4" ])
        expect(data.variants.map(&:scale)).to eq([ "1:6", "1:4" ])
        expect(data.variants.map(&:full_price)).to eq([ BigDecimal("239"), BigDecimal("349") ])
        expect(data.variants.map(&:deposit_price)).to eq([ BigDecimal("79"), BigDecimal("129") ])
        expect(data.variants.map(&:remaining_balance)).to eq([ BigDecimal("160"), BigDecimal("220") ])
        expect(data.variants.map(&:position)).to eq([ 0, 1 ])
      end

      it "gives each variant a stable key built from the supplier's option IDs" do
        expect(data.variants.map(&:key)).to eq([ "71240:1207", "71240:1208" ])
        expect(data.variants.map(&:options)).to eq([ { "figure scale" => "1:6" }, { "figure scale" => "1:4" } ])
      end

      it "maps per-scale dimensions to the matching variant" do
        expect(data.variants.map { |variant| variant.dimensions.slice("height", "width", "depth") }).to eq(
          [ { "height" => 33, "width" => 11, "depth" => 11 }, { "height" => 50, "width" => 16, "depth" => 16 } ]
        )
        expect(data.dimensions).to be_nil
      end

      it "keeps both scales on the product and maps the slash-separated price lists without the storefront" do
        expect(data.scale).to eq("1:6/1:4")

        offline = parse_fnc_product("yagami", auxiliary: {})
        expect(offline.variants.map(&:full_price)).to eq([ BigDecimal("239"), BigDecimal("349") ])
        expect(offline.variants.map(&:deposit_price)).to eq([ BigDecimal("79"), BigDecimal("129") ])
        expect(offline.variants.map(&:price_source).uniq).to eq([ "specification_field" ])
      end

      it "does not present an ID shared by all combinations as a variant ID" do
        expect(data.variants.map(&:external_id)).to eq([ nil, nil ])
        expect(data.variants.map { |variant| variant.raw["base_variant_id"] }.uniq).to eq([ "24392" ])
      end

      it "does not invent a franchise the page does not name" do
        expect(data.franchise).to be_nil
      end
    end

    context "with a product sold in two versions (Ruri & Hiyoko)" do
      let(:data) { parse_fnc_product("ruri") }

      it "creates a variant per version, each with the supplier's variant ID" do
        expect(data.variants.map(&:name)).to eq(%w[Regular Pink])
        expect(data.variants.map(&:options)).to eq([ { "Version" => "Regular" }, { "Version" => "Pink" } ])
        expect(data.variants.map(&:external_id)).to eq(%w[24414 24415])
        expect(data.variants.map(&:full_price)).to eq([ BigDecimal("249"), BigDecimal("249") ])
        expect(data.variants.map(&:deposit_price)).to eq([ BigDecimal("89"), BigDecimal("89") ])
      end

      it "never turns the payment choices into variants" do
        names = data.variants.map(&:name).join(" ")

        expect(names).not_to match(/deposit|payment/i)
        expect(data.variants.size).to eq(2)
      end
    end

    it "refuses to enumerate an unreasonable number of combinations" do
      data = described_class.new(fnc_source("ruri"), max_variants: 1).call

      expect(data.warnings.map(&:code)).to include("too_many_variants")
    end
  end

  describe "an in-stock product without payment options (Naruto)" do
    let(:data) { parse_fnc_product("naruto_in_stock") }
    let(:variant) { data.variants.sole }

    it "takes the listed price as the full price and reports no deposit" do
      expect(variant.full_price).to eq(BigDecimal("285"))
      expect(variant.deposit_price).to be_nil
      expect(variant.remaining_balance).to be_nil
      expect(variant.installment_plan).to eq([])
    end

    it "detects availability, type and features" do
      expect(data.availability).to eq("in_stock")
      expect(data.product_type).to eq("Action Figure")
      expect(data.features).to contain_exactly("LED", "Licensed", "Action Figure")
      expect(data.franchise).to eq("Naruto")
      expect(data.dimensions).to include("height" => 27.5, "unit" => "cm")
    end

    it "leaves unknown attributes empty" do
      expect(data).to have_attributes(release_date: nil, release_date_raw: nil, edition_size: nil, material: nil)
    end
  end

  describe "full price versus deposit" do
    # The page no longer states its full price anywhere and the storefront
    # lookup is unavailable. The only price left is the $209 deposit.
    let(:html_without_full_price) do
      mutated_fnc_html("messmer") do |doc|
        remove_fnc_spec_field(doc, "Price")
        erase_fnc_text(doc, "609USD")
      end
    end

    it "reports the full price as unknown rather than passing off the deposit" do
      data = parse_fnc_html(html_without_full_price, "messmer")
      variant = data.variants.sole

      expect(variant.full_price).to be_nil
      expect(variant.deposit_price).to eq(BigDecimal("209"))
      expect(variant.remaining_balance).to be_nil
      warning = data.warnings.find { |entry| entry.code == "full_price_unknown" }
      expect(warning).to have_attributes(severity: "error", field: "full_price")
    end

    it "still recognises the listed price as the deposit when no deposit field exists either" do
      html = mutated_fnc_html("messmer") do |doc|
        remove_fnc_spec_field(doc, "Price")
        remove_fnc_spec_field(doc, "Deposit")
        erase_fnc_text(doc, "609USD")
        erase_fnc_text(doc, "209USD")
      end
      variant = parse_fnc_html(html, "messmer").variants.sole

      expect(variant.full_price).to be_nil
      expect(variant.deposit_price).to eq(BigDecimal("209"))
    end

    it "prefers the storefront price and flags a specification field that disagrees with it" do
      html = mutated_fnc_html("messmer") do |doc|
        doc.css("dl.productView-info dt").find { |term| term.text.strip == "Price:" }.next_element.content = "599USD"
      end
      data = parse_fnc_html(html, "messmer", auxiliary: fnc_auxiliary("messmer"))
      variant = data.variants.sole

      expect(variant.full_price).to eq(BigDecimal("609"))
      expect(variant.price_source).to eq("storefront_option_price")
      expect(data.warnings.map(&:code)).to include("full_price_mismatch")
    end

    it "ignores a storefront lookup that failed" do
      auxiliary = fnc_auxiliary("messmer")
      auxiliary["option_prices"].each { |lookup| lookup.merge!("status" => 500, "body" => "", "error" => "HTTP 500") }
      variant = parse_fnc_product("messmer", auxiliary: auxiliary).variants.sole

      expect(variant.full_price).to eq(BigDecimal("609"))
      expect(variant.price_source).to eq("specification_field")
    end
  end

  describe "incomplete product data" do
    it "returns nil for every specification the page lacks, with the product still usable" do
      html = mutated_fnc_html("messmer") do |doc|
        [ "Brand", "Product name", "ES", "Scale", "Size", "Materials", "Estimated release time" ].each { |label| remove_fnc_spec_field(doc, label) }
      end
      data = parse_fnc_html(html, "messmer", auxiliary: fnc_auxiliary("messmer"))

      expect(data).to have_attributes(edition_size: nil, material: nil, dimensions: nil, release_date: nil, release_date_raw: nil)
      expect(data.external_id).to eq("21577")
      expect(data.variants.sole.full_price).to eq(BigDecimal("609"))
      expect(data.images.size).to eq(5)
    end

    it "keeps an unparseable release date as raw text with a warning instead of a guessed date" do
      html = mutated_fnc_html("messmer") do |doc|
        doc.css("dl.productView-info dt").find { |term| term.text.strip == "Estimated release time:" }.next_element.content = "when it is ready"
      end
      data = parse_fnc_html(html, "messmer", auxiliary: fnc_auxiliary("messmer"))

      expect(data.release_date).to be_nil
      expect(data.release_date_raw).to eq("when it is ready")
      expect(data.warnings.map(&:field)).to include("release_date")
    end

    it "keeps unparseable dimensions as raw source text only" do
      html = mutated_fnc_html("messmer") do |doc|
        doc.css("dl.productView-info dt").find { |term| term.text.strip == "Size:" }.next_element.content = "very large"
      end
      data = parse_fnc_html(html, "messmer", auxiliary: fnc_auxiliary("messmer"))

      expect(data.dimensions).to be_nil
      expect(data.source_values.to_json).to include("very large")
    end
  end

  # The "Estimated Shipping cost" table of the description, for the person
  # who enters the shipping of a variant from 1000 USD on (#48).
  describe "the shipping costs the description states" do
    def shipping_costs(html) = parse_fnc_html(html, "yagami", auxiliary: fnc_auxiliary("yagami")).source_values["shipping_costs"]

    # Every copy of the table on the page: the description is on it twice.
    def shipping_tables(doc) = doc.css("table").select { |table| table.text.include?("Shipping cost range") }
    def shipping_row(table, region) = table.css("tr").find { |row| row.css("td").first.text.include?(region) }

    it "keeps the rows that state a number, as written, in page order, once" do
      expect(fnc_page("yagami").doc.css("table").size).to eq(2)
      expect(parse_fnc_product("yagami").source_values["shipping_costs"]).to eq([
        { "region" => "United States", "cost" => "$40/40-65USD" },
        { "region" => "CANADA/AU", "cost" => "$50/50-75USD" },
        { "region" => "EU", "cost" => "$50/50-75USD" }
      ])
      expect(parse_fnc_product("naruto_in_stock").source_values["shipping_costs"]).to eq([
        { "region" => "United States", "cost" => "$40USD" },
        { "region" => "EU", "cost" => "$40USD" }
      ])
    end

    it "keeps nothing where the page states no number" do
      %w[messmer ruri].each do |name|
        expect(fnc_page(name).description_lines).to include("United States | / | $USD")
        expect(parse_fnc_product(name).source_values).not_to have_key("shipping_costs")
      end
    end

    it "converts nothing and reads a scale or version where one is stated" do
      html = mutated_fnc_html("yagami") do |doc|
        shipping_tables(doc).each do |table|
          shipping_row(table, "United States").css("td")[2].content = "$200-450USD"
          shipping_row(table, "EU").css("td")[1].content = "1/4"
        end
      end

      expect(shipping_costs(html)).to eq([
        { "region" => "United States", "cost" => "$200-450USD" },
        { "region" => "CANADA/AU", "cost" => "$50/50-75USD" },
        { "region" => "EU", "scale_version" => "1/4", "cost" => "$50/50-75USD" }
      ])
    end

    it "recognises the table by its heading row, not by where it stands or the order of its columns" do
      html = mutated_fnc_html("yagami") do |doc|
        shipping_tables(doc).each do |table|
          table.css("tr").each { |row| row.css("td").reverse_each { |cell| row.add_child(cell) } }
          table.add_previous_sibling("<table><tbody><tr><td>Deposit</td><td>79USD</td></tr><tr><td>Region</td><td>EU 50USD</td></tr></tbody></table>")
        end
      end

      expect(shipping_costs(html)).to eq(parse_fnc_product("yagami").source_values["shipping_costs"])
    end

    it "reads no other table" do
      html = mutated_fnc_html("yagami") do |doc|
        shipping_tables(doc).each { |table| table.css("tr").first.css("td")[2].content = "Price range" }
      end

      expect(shipping_costs(html)).to be_nil
    end
  end
end
