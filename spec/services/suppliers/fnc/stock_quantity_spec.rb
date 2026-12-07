require "rails_helper"

# The quantity FNC states for a product. Established on the recorded pages:
# goods in stock carry a number (BCData "stock"), pre-orders carry none.
RSpec.describe "FNC stock quantity" do
  def lookup_bodies(auxiliary)
    auxiliary.fetch("option_prices").each do |entry|
      body = JSON.parse(entry["body"])
      yield body["data"], entry
      entry["body"] = JSON.generate(body)
    end
    auxiliary
  end

  it "reads the stated quantity of a product in stock (Naruto)" do
    data = parse_fnc_product("naruto_in_stock")

    expect(data.availability).to eq("in_stock")
    expect(data.stock_quantity).to eq(1)
    expect(data.variants.sole).to have_attributes(key: "default", stock_quantity: 1)
  end

  it "leaves the quantity empty for pre-orders, which state none" do
    %w[messmer yagami ruri].each do |name|
      data = parse_fnc_product(name)

      expect(data.availability).to eq("preorder")
      expect(data.stock_quantity).to be_nil, "expected #{name} to have no product quantity"
      expect(data.variants.map(&:stock_quantity)).to all(be_nil), "expected #{name} to have no variant quantities"
    end
  end

  it "reads the quantity of each variant from its own storefront lookup" do
    quantities = { "1:6" => 4, "1:4" => 0 }
    auxiliary = lookup_bodies(fnc_auxiliary("yagami")) do |lookup, entry|
      scale = entry["variant_key"] == parse_fnc_product("yagami").variants.first.key ? "1:6" : "1:4"
      lookup["stock"] = quantities.fetch(scale)
    end
    data = parse_fnc_product("yagami", auxiliary: auxiliary)

    expect(data.variants.to_h { |variant| [ variant.name, variant.stock_quantity ] }).to eq(quantities)
    expect(data.stock_quantity).to be_nil
  end

  it "does not hand the product's quantity to variants that state none" do
    html = mutated_fnc_html("yagami") do |doc|
      script = doc.css("script").find { |node| node.text.include?("var BCData") }
      script.content = script.text.sub('"stock":null', '"stock":7')
    end
    data = parse_fnc_html(html, "yagami", auxiliary: fnc_auxiliary("yagami"))

    expect(data.stock_quantity).to eq(7)
    expect(data.variants.map(&:stock_quantity)).to all(be_nil)
  end

  it "keeps an explicit zero apart from a missing quantity" do
    html = mutated_fnc_html("naruto_in_stock") do |doc|
      script = doc.css("script").find { |node| node.text.include?("var BCData") }
      script.content = script.text.sub('"stock":1', '"stock":0')
    end

    expect(parse_fnc_html(html, "naruto_in_stock").stock_quantity).to eq(0)
  end

  it "does not turn \"sold out\" without a number into a quantity of zero" do
    html = mutated_fnc_html("naruto_in_stock") do |doc|
      script = doc.css("script").find { |node| node.text.include?("var BCData") }
      script.content = script.text.sub('"stock":1', '"stock":null').sub('"instock":true', '"instock":false')
    end
    data = parse_fnc_html(html, "naruto_in_stock")

    expect(data.availability).to eq("out_of_stock")
    expect(data.stock_quantity).to be_nil
    expect(data.variants.sole.stock_quantity).to be_nil
  end

  describe "stored with the product" do
    let(:supplier) { create(:fnc_supplier) }
    let(:product) { create(:product, supplier: supplier, external_id: fnc_id("naruto_in_stock"), source_url: fnc_url("naruto_in_stock")) }

    def persist(data)
      Synchronization::ProductPersister.new(product, data).save!
    end

    it "saves the quantity of the product and of its variant" do
      persist(parse_fnc_product("naruto_in_stock"))

      expect(product.reload.stock_quantity).to eq(1)
      expect(product.variants.sole.stock_quantity).to eq(1)
    end

    it "updates the quantity without recording a change of the product" do
      persist(parse_fnc_product("naruto_in_stock"))
      changed_at = product.reload.content_changed_at
      changes = product.changes_log.count

      data = parse_fnc_product("naruto_in_stock")
      data.stock_quantity = 5
      data.variants.sole.stock_quantity = 5
      result = travel_to(1.hour.from_now) { persist(data) }

      expect(result.outcome).to eq(:unchanged)
      expect(product.reload).to have_attributes(stock_quantity: 5, content_changed_at: changed_at)
      expect(product.variants.sole.stock_quantity).to eq(5)
      expect(product.changes_log.count).to eq(changes)
    end

    it "clears the quantity when the supplier no longer states one" do
      persist(parse_fnc_product("naruto_in_stock"))

      data = parse_fnc_product("naruto_in_stock")
      data.stock_quantity = nil
      data.variants.sole.stock_quantity = nil
      persist(data)

      expect(product.reload.stock_quantity).to be_nil
      expect(product.variants.sole.stock_quantity).to be_nil
    end

    it "refuses a negative quantity" do
      expect(build(:product, stock_quantity: -1)).not_to be_valid
      expect(build(:product_variant, stock_quantity: -1)).not_to be_valid
      expect(build(:product_variant, stock_quantity: 0)).to be_valid
    end
  end
end
