require "rails_helper"

RSpec.describe "Change detection" do
  def state_of(data) = Synchronization::ContentState.from_data(data)

  # Changes between the real product and a copy modified by the block.
  def changes_after(name = "messmer")
    before = state_of(parse_fnc_product(name))
    data = parse_fnc_product(name)
    yield data
    Synchronization::ChangeDetector.new(before, state_of(data)).changes
  end

  describe Synchronization::ChangeDetector do
    it "reports nothing when the content is the same" do
      before = state_of(parse_fnc_product("messmer"))
      after = state_of(parse_fnc_product("messmer"))

      expect(described_class.new(before, after).changes).to be_empty
      expect(Synchronization::ContentState.digest(before)).to eq(Synchronization::ContentState.digest(after))
    end

    it "ignores provenance, warnings and other non-content details" do
      changes = changes_after do |data|
        data.warn("anything", "noise")
        data.source_values = { "different" => true }
        data.raw = { "also" => "different" }
        data.variants.first.price_source = "specification_field"
        data.variants.first.external_id = "999"
        data.dimensions = data.dimensions.merge("raw" => "68 x 59 x 42 cm")
        data.images.each { |image| image.byte_size = 1 }
      end

      expect(changes).to be_empty
    end

    it "detects a full price change with the old and new amount" do
      change = changes_after { |data| data.variants.first.full_price = BigDecimal("649") }.sole

      expect(change).to have_attributes(change_type: "price_change", field_name: "variants.default.full_price")
      expect(change.previous_value).to eq("variant" => "Default", "value" => "609.00", "currency" => "USD")
      expect(change.new_value).to eq("variant" => "Default", "value" => "649.00", "currency" => "USD")
    end

    it "detects deposit, balance, instalment and currency changes as price changes" do
      changes = changes_after do |data|
        variant = data.variants.first
        variant.deposit_price = BigDecimal("229")
        variant.remaining_balance = BigDecimal("380")
        variant.installment_plan = [ { "label" => "First month", "amount" => "380.00" } ]
        variant.currency = "EUR"
      end

      expect(changes.map(&:change_type).uniq).to eq([ "price_change" ])
      expect(changes.map(&:field_name)).to contain_exactly(
        "variants.default.deposit_price", "variants.default.remaining_balance", "variants.default.installment_plan", "variants.default.currency"
      )
    end

    it "detects a price becoming unknown" do
      change = changes_after { |data| data.variants.first.full_price = nil }.sole

      expect(change.change_type).to eq("price_change")
      expect(change.new_value["value"]).to be_nil
    end

    it "detects a release date change once, with raw text and date" do
      change = changes_after do |data|
        data.release_date_raw = "Q4 2027"
        data.release_date = Date.new(2027, 12, 31)
      end.sole

      expect(change).to have_attributes(change_type: "release_date_change", field_name: "release_date")
      expect(change.previous_value).to eq("raw" => "Q3 2027", "date" => "2027-09-30")
      expect(change.new_value).to eq("raw" => "Q4 2027", "date" => "2027-12-31")
    end

    it "detects an availability change" do
      change = changes_after { |data| data.availability = "in_stock" }.sole

      expect(change).to have_attributes(change_type: "availability_change", field_name: "availability", previous_value: "preorder", new_value: "in_stock")
    end

    it "detects added and removed variants" do
      removed = changes_after("yagami") { |data| data.variants.pop }.sole
      expect(removed).to have_attributes(change_type: "variant_removed", field_name: "variants.71240:1208", new_value: nil)
      expect(removed.previous_value).to include("name" => "1:4", "full_price" => "349.00")

      added = changes_after("yagami") do |data|
        data.variants << Suppliers::VariantData.new(key: "71240:1209", name: "1:3", full_price: BigDecimal("499"), currency: "USD", position: 2)
      end.sole
      expect(added).to have_attributes(change_type: "variant_added", field_name: "variants.71240:1209", previous_value: nil)
      expect(added.new_value).to include("name" => "1:3", "full_price" => "499.00")
    end

    it "detects per-variant changes without confusing variants" do
      changes = changes_after("yagami") { |data| data.variants.last.full_price = BigDecimal("359") }

      expect(changes.sole).to have_attributes(change_type: "price_change", field_name: "variants.71240:1208.full_price")
      expect(changes.sole.previous_value).to include("variant" => "1:4", "value" => "349.00")
    end

    it "detects removed and added gallery images" do
      removed_url = parse_fnc_product("messmer").images.last.original_url
      change = changes_after { |data| data.images.pop }.sole

      expect(change).to have_attributes(change_type: "gallery_change", field_name: "images")
      expect(change.previous_value).to include("count" => 5)
      expect(change.new_value).to include("count" => 4, "removed" => [ removed_url ], "added" => [], "reordered" => false, "urls_changed" => 0)
    end

    it "detects a reordered gallery and a changed primary image" do
      change = changes_after { |data| data.images.rotate! }.sole

      expect(change.new_value).to include("count" => 5, "reordered" => true, "added" => [], "removed" => [])
      expect(change.new_value["primary"]).not_to eq(change.previous_value["primary"])
    end

    it "detects an image whose URL changed" do
      change = changes_after { |data| data.images.first.original_url = data.images.first.source_url }.sole

      expect(change.new_value).to include("urls_changed" => 1, "reordered" => false)
    end

    it "detects other attribute changes and shortens very long values" do
      changes = changes_after do |data|
        data.edition_size = 50
        data.description = "x" * 5_000
      end

      expect(changes.map(&:change_type).uniq).to eq([ "attribute_change" ])
      expect(changes.find { |change| change.field_name == "edition_size" }).to have_attributes(previous_value: 30, new_value: 50)
      expect(changes.find { |change| change.field_name == "description" }.new_value.length).to be < 2_100
    end
  end

  describe Synchronization::ProductPersister do
    let(:supplier) { create(:fnc_supplier) }
    let(:product) { create(:product, supplier: supplier, external_id: "21577", source_url: fnc_url("messmer")) }

    def save(data, at: Time.current)
      travel_to(at) { described_class.new(product.reload, data).save! }
    end

    it "publishes a product on its first extraction" do
      # Within a week of the gallery's first picture (30 November 2026): new at first sight (first_picture_spec.rb has the others).
      product.update_columns(first_seen_at: Time.utc(2026, 12, 1, 9))
      result = save(parse_fnc_product("messmer"), at: Time.utc(2026, 12, 1, 10))

      expect(result.outcome).to eq(:created)
      expect(product.reload).to have_attributes(extraction_status: "complete", needs_review: false, consecutive_failures: 0)
      expect(product.published_at).to be_present
      expect(product.content_changed_at).to eq(product.published_at)
      expect(product.content_hash).to match(/\A\h{64}\z/)
      expect(product.variants.count).to eq(1)
      expect(product.images.count).to eq(5)
      expect(product.changes_log.sole).to have_attributes(change_type: "created")
    end

    it "changes nothing but the scrape time when the product is unchanged" do
      save(parse_fnc_product("messmer"), at: Time.zone.parse("2026-12-01 10:00"))
      published_at, changed_at, digest = product.reload.values_at(:published_at, :content_changed_at, :content_hash)
      result = save(parse_fnc_product("messmer"), at: Time.zone.parse("2026-12-02 10:00"))

      expect(result.outcome).to eq(:unchanged)
      expect(result.changes).to be_empty
      expect(product.reload).to have_attributes(published_at: published_at, content_changed_at: changed_at, content_hash: digest)
      expect(product.last_scraped_at).to eq(Time.zone.parse("2026-12-02 10:00"))
      expect(product.changes_log.count).to eq(1)
      expect(product.images.count).to eq(5)
    end

    # The first reading after the parser learnt to keep them (#48) is one
    # of these: the shipping costs a page states are source values, kept
    # for the import layer, and no change of the product.
    it "records no change for a reading that differs only in the shipping costs it states" do
      reading = -> { parse_fnc_product("yagami").tap { |data| data.external_id = "21577" } }
      before = reading.call
      before.source_values = before.source_values.except("shipping_costs")
      save(before, at: Time.zone.parse("2026-12-01 10:00"))
      changed_at, digest = product.reload.values_at(:content_changed_at, :content_hash)
      expect(product.source_values).not_to have_key("shipping_costs")

      result = save(reading.call, at: Time.zone.parse("2026-12-02 10:00"))

      expect(result.outcome).to eq(:unchanged)
      expect(result.changes).to be_empty
      expect(product.reload).to have_attributes(content_changed_at: changed_at, content_hash: digest)
      expect(product.changes_log.count).to eq(1)
      expect(product.source_values["shipping_costs"].map { |row| row["cost"] }).to eq([ "$40/40-65USD", "$50/50-75USD", "$50/50-75USD" ])

      other = reading.call
      other.source_values["shipping_costs"].first["cost"] = "$200-450USD"
      expect(save(other, at: Time.zone.parse("2026-12-03 10:00")).outcome).to eq(:unchanged)
      expect(product.reload.content_changed_at).to eq(changed_at)
    end

    it "records every meaningful change and moves content_changed_at" do
      save(parse_fnc_product("messmer"), at: Time.zone.parse("2026-12-01 10:00"))
      data = parse_fnc_product("messmer")
      data.variants.first.full_price = BigDecimal("649")
      data.variants.first.remaining_balance = BigDecimal("440")
      data.availability = "in_stock"
      data.images.pop
      result = save(data, at: Time.zone.parse("2026-12-05 08:00"))

      expect(result.outcome).to eq(:updated)
      expect(product.reload.content_changed_at).to eq(Time.zone.parse("2026-12-05 08:00"))
      expect(product.published_at).to eq(Time.zone.parse("2026-12-01 10:00"))
      expect(product).to have_attributes(min_full_price: BigDecimal("649"), availability: "in_stock")
      expect(product.images.count).to eq(4)
      expect(product.changes_log.where(detected_at: Time.zone.parse("2026-12-05 08:00")).pluck(:change_type))
        .to contain_exactly("price_change", "price_change", "availability_change", "gallery_change")
    end

    it "adds and removes variants and keeps exactly one primary image through reordering" do
      save(parse_fnc_product("yagami").tap { |data| data.external_id = "21577" })
      data = parse_fnc_product("yagami")
      data.variants.shift
      data.images.rotate!
      data.images.each_with_index do |image, index|
        image.position = index
        image.primary = index.zero?
      end
      result = save(data)

      expect(result.changes.map(&:change_type)).to contain_exactly("variant_removed", "gallery_change")
      expect(product.reload.variants.pluck(:name)).to eq([ "1:4" ])
      expect(product.images.where(primary: true).count).to eq(1)
      expect(product.images.order(:position).first.image_key).to eq(data.images.first.key)
    end

    # Every second reading of an unchanged gallery used to take the mark away (#177).
    it "keeps the primary image through further readings of the same gallery, and gives it back to one that lost it" do
      primary = -> { product.reload.images.where(primary: true).pluck(:image_key) }
      stated = [ parse_fnc_product("yagami").images.find(&:primary).key ]

      3.times do
        save(parse_fnc_product("yagami"))
        expect(primary.call).to eq(stated)
      end

      product.images.update_all(primary: false)
      result = save(parse_fnc_product("yagami"))
      expect(primary.call).to eq(stated)
      expect(result.changes).to be_empty
    end

    it "links images to variants when the supplier associates them" do
      data = parse_fnc_product("yagami")
      data.variants.first.image_keys = [ data.images.first.key ]
      save(data)
      variant = product.reload.variants.first

      expect(variant.images.pluck(:image_key)).to eq([ data.images.first.key ])

      data = parse_fnc_product("yagami")
      save(data)
      expect(variant.reload.images).to be_empty
    end

    it "marks a product with error-level warnings as partial and needing review" do
      data = parse_fnc_product("messmer")
      data.variants.first.full_price = nil
      data.warn("full_price_unknown", "No reliable full price.", field: "full_price", severity: "error")
      save(data)

      expect(product.reload).to have_attributes(extraction_status: "partial", needs_review: true, min_full_price: nil)
      expect(product.warnings.sole).to include("code" => "full_price_unknown", "severity" => "error")
    end

    it "keeps a human review valid until the content changes again" do
      warned = lambda do
        parse_fnc_product("messmer").tap { |data| data.warn("price_role_unclear", "Check the price.", field: "full_price", severity: "review") }
      end
      save(warned.call)
      expect(product.reload.needs_review).to be(true)

      product.update!(needs_review: false, reviewed_at: Time.current)
      save(warned.call)
      expect(product.reload.needs_review).to be(false)

      save(warned.call.tap { |data| data.variants.first.full_price = BigDecimal("700") })
      expect(product.reload).to have_attributes(needs_review: true, reviewed_at: nil)
    end

    it "relists a delisted product and says so in the history" do
      save(parse_fnc_product("messmer"))
      product.update!(delisted_at: 1.day.ago, availability: "discontinued", consecutive_not_found: 3)
      result = save(parse_fnc_product("messmer"))

      expect(result.outcome).to eq(:updated)
      expect(product.reload).to have_attributes(delisted_at: nil, availability: "preorder", consecutive_not_found: 0)
      expect(product.changes_log.pluck(:change_type)).to include("relisted", "availability_change")
    end

    it "is transactional: a failure while saving leaves the previous data intact" do
      save(parse_fnc_product("messmer"))
      data = parse_fnc_product("messmer")
      data.variants.first.full_price = BigDecimal("649")
      data.images.last.original_url = "not-a-url"

      expect { save(data) }.to raise_error(ActiveRecord::RecordInvalid)
      expect(product.reload.min_full_price).to eq(BigDecimal("609"))
      expect(product.variants.sole.full_price).to eq(BigDecimal("609"))
      expect(product.images.count).to eq(5)
      expect(product.changes_log.count).to eq(1)
    end
  end

  describe "money columns" do
    it "are fixed-point decimals, never floats" do
      money = {
        ProductVariant => %w[full_price deposit_price remaining_balance],
        Product => %w[min_full_price max_full_price]
      }
      money.each do |model, columns|
        columns.each do |name|
          column = model.columns_hash.fetch(name)
          expect([ column.type, column.precision, column.scale ]).to eq([ :decimal, 12, 2 ]), "#{model}.#{name}"
        end
      end
      float_columns = [ Product, ProductVariant, ProductImage ].flat_map { |model| model.columns.select { |column| column.type == :float }.map(&:name) }
      expect(float_columns).to be_empty
    end

    it "round-trips amounts exactly" do
      variant = create(:product_variant, full_price: BigDecimal("1234567.89"), deposit_price: BigDecimal("0.10"), remaining_balance: nil)

      expect(variant.reload.full_price).to eq(BigDecimal("1234567.89"))
      expect(variant.deposit_price + BigDecimal("0.20")).to eq(BigDecimal("0.30"))
      expect(Api::V1::ProductSerializer.money(variant.full_price)).to eq("1234567.89")
      expect(Api::V1::ProductSerializer.money(nil)).to be_nil
    end
  end
end
