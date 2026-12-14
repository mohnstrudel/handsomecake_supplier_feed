require "rails_helper"

RSpec.describe Imports::Successors::Rule do
  let(:supplier) { create(:fnc_supplier) }
  let!(:old) { closed_preorder(supplier: supplier) }
  let!(:fresh) { new_listing(supplier: supplier) }

  def predecessors(prepared = fresh) = described_class.predecessors(prepared.reload)
  def successors(prepared = old) = described_class.successors(prepared.reload)

  it "pairs a new listing in stock with the product of the shop whose pre-order closed" do
    candidate = predecessors.sole

    expect(candidate).to have_attributes(product: old, listing: old.supplier_product, successor: fresh, new_listing: fresh.supplier_product, pre_order: "title")
    expect(candidate).to be_complete
    expect(candidate.pairs.map { |pair| [ pair.old, pair.new ] }).to eq([ [ old.variants.sole, fresh.variants.sole ] ])
    expect(candidate.basis).to include("studio" => "Singularity Studio", "character" => "Messmer", "complete" => true, "unpaired" => { "product" => [], "listing" => [] })
    expect(candidate.basis["former_listing"]).to include("id" => old.supplier_product.id, "delisted" => true, "pre_order" => "title")
    expect(successors.map(&:successor)).to eq([ fresh ])
  end

  describe "the old listing" do
    it "counts as closed when it is delisted, discontinued or sold out" do
      %i[discontinued out_of_stock].each_with_index do |closed, index|
        other = closed_preorder(supplier: supplier, closed: closed, character: "Rellana #{index}")
        listing = new_listing(supplier: supplier, character: "Rellana #{index}")

        expect(predecessors(listing).map(&:product)).to eq([ other ])
      end
    end

    it "is no candidate while its pre-order is open" do
      old.supplier_product.update!(availability: "preorder", delisted_at: nil)

      expect(predecessors).to be_empty
      expect(successors).to be_empty
    end

    it "is a pre-order by its title, or by the availability the feed recorded before it closed" do
      # Only sold out (#68): a candidate only where it was a pre-order.
      listing = old.supplier_product
      listing.update!(original_title: "Singularity Studio Messmer with LED", availability: "out_of_stock", delisted_at: nil)
      expect(predecessors).to be_empty

      create(:product_change, product: listing, change_type: "availability_change", field_name: "availability", previous_value: "preorder", new_value: "out_of_stock")
      expect(predecessors.sole).to have_attributes(pre_order: "recorded", known_as: "pre_order")

      # Sold out after it had been in stock: the last open availability was "in_stock".
      create(:product_change, product: listing, change_type: "availability_change", field_name: "availability", previous_value: "in_stock", new_value: "out_of_stock",
                              detected_at: 1.minute.from_now)
      expect(predecessors).to be_empty
    end

    # #68 (owner, 2026-12-13, decision 5 of #51): a listing that is gone or
    # shown as discontinued counts whatever it was before.
    describe "that was in stock" do
      it "is an old side once it is gone, whatever it was before, with or without a change recorded" do
        gone = closed_in_stock(supplier: supplier, character: "Rellana")
        fresh = new_listing(supplier: supplier, character: "Rellana")

        candidate = predecessors(fresh).sole
        expect(candidate).to have_attributes(product: gone, known_as: "gone", pre_order: nil)
        expect(candidate.basis["former_listing"]).to include("id" => gone.supplier_product.id, "delisted" => true, "known_as" => "gone", "pre_order" => nil)
        expect(successors(gone).map(&:successor)).to eq([ fresh ])

        ProductChange.where(product: gone.supplier_product).delete_all
        expect(predecessors(fresh).sole).to have_attributes(known_as: "gone", pre_order: nil)
      end

      it "is an old side when it is shown as discontinued and not gone" do
        discontinued = closed_in_stock(supplier: supplier, character: "Rellana", closed: :discontinued)
        fresh = new_listing(supplier: supplier, character: "Rellana")

        expect(discontinued.supplier_product).not_to be_delisted
        expect(predecessors(fresh).sole).to have_attributes(product: discontinued, known_as: "discontinued", pre_order: nil)
        expect(successors(discontinued).sole.basis["former_listing"]).to include("delisted" => false, "availability" => "discontinued", "known_as" => "discontinued")
      end

      it "is no old side while it is only sold out, on either side of the rule" do
        sold_out = closed_in_stock(supplier: supplier, character: "Rellana", closed: :out_of_stock)
        fresh = new_listing(supplier: supplier, character: "Rellana")

        expect(predecessors(fresh)).to be_empty
        expect(successors(sold_out)).to be_empty
      end

      it "is no old side while it is in stock itself, nor once it comes back" do
        listing = closed_in_stock(supplier: supplier, character: "Rellana")
        fresh = new_listing(supplier: supplier, character: "Rellana")

        listing.supplier_product.update!(availability: "in_stock", delisted_at: nil)
        expect(predecessors(fresh)).to be_empty
        expect(successors(listing)).to be_empty
      end
    end

    it "stays a pre-order where it is gone, by its title and by its recorded availability" do
      expect(predecessors.sole).to have_attributes(known_as: "pre_order", pre_order: "title")

      old.supplier_product.update!(original_title: "Singularity Studio Messmer with LED")
      create(:product_change, product: old.supplier_product, change_type: "delisted", field_name: "delisted_at", previous_value: { "availability" => "preorder" }, new_value: {})
      expect(predecessors.sole).to have_attributes(known_as: "pre_order", pre_order: "recorded")
      expect(predecessors.sole.basis["former_listing"]).to include("delisted" => true, "availability" => "discontinued", "known_as" => "pre_order")
    end

    it "stays a pre-order where it is shown as discontinued or sold out" do
      %i[discontinued out_of_stock].each_with_index do |closed, index|
        closed_preorder(supplier: supplier, closed: closed, character: "Rellana #{index}")
        listing = new_listing(supplier: supplier, character: "Rellana #{index}")

        expect(predecessors(listing).sole).to have_attributes(known_as: "pre_order", pre_order: "title")
      end
    end

    it "is looked for among the same supplier's listings only" do
      old.supplier_product.update!(supplier: create(:supplier))

      expect(predecessors).to be_empty
    end
  end

  describe "the new listing" do
    it "is no candidate when it is not in stock, delisted or not extracted" do
      listing = fresh.supplier_product
      [ { availability: "preorder" }, { delisted_at: Time.current }, { published_at: nil, extraction_status: "failed" } ].each do |change|
        listing.update_columns(change)
        expect(predecessors).to be_empty
        listing.update_columns(availability: "in_stock", delisted_at: nil, published_at: 1.day.ago, extraction_status: "complete")
      end
      expect(predecessors).to be_present
    end

    it "is no candidate when it is held or in the shop itself" do
      fresh.update!(hold: "paused")
      expect(predecessors).to be_empty

      fresh.update!(hold: nil)
      fresh.create_shop_product!(shopify_product_id: "gid://shopify/Product/1", origin: "existing", linked_by: "owner@example.com")
      expect(predecessors).to be_empty
      expect(successors).to be_empty
    end

    it "states a studio and a character" do
      fresh.supplier_product.update!(studio: nil)
      expect(predecessors).to be_empty

      fresh.supplier_product.update!(studio: "Singularity Studio", character: " ")
      expect(predecessors).to be_empty
    end
  end

  describe "the names" do
    it "take another studio or another character for another statue" do
      fresh.supplier_product.update!(studio: "Dragon Studio")
      expect(predecessors).to be_empty

      fresh.supplier_product.update!(studio: "Singularity Studio", character: "Malenia")
      expect(predecessors).to be_empty
    end

    it "match a studio without its generic words and its spaces, and a character without its spaces (#68)" do
      old.update!(studio: "Other Name", character: "Other Name")
      old.supplier_product.update!(studio: "Ling Yue Studio", character: "Hu Tao")
      fresh.supplier_product.update!(studio: "LingYue", character: "HuTao")
      expect(predecessors.map(&:product)).to eq([ old ])

      fresh.supplier_product.update!(studio: "ling-yue TOYS", character: "Tao Hu")
      expect(predecessors.map(&:product)).to eq([ old ])

      # Letters out of order are another name; the words of a studio are not generic.
      fresh.supplier_product.update!(studio: "LingYue", character: "Tahu O")
      expect(predecessors).to be_empty
      fresh.supplier_product.update!(studio: "Ling Yue Art", character: "HuTao")
      expect(predecessors).to be_empty
    end

    it "match however a name is written and in any word order, the product's or its listing's" do
      old.update!(character: "Messmer the Impaler", studio: "Other Name")
      old.supplier_product.update!(character: "The Impaler, Messmer", studio: "SINGULARITY-studio")
      fresh.supplier_product.update!(character: "Impaler the Messmer", studio: "Singularity Studio")

      expect(predecessors.map(&:product)).to eq([ old ])
    end
  end

  describe "the variants" do
    it "need at least one pair with the same scale, edition and colour" do
      old.variants.sole.update!(edition: "Deluxe")

      expect(predecessors).to be_empty
    end

    it "keep two editions apart also where the old listing was in stock and is gone" do
      gone = closed_in_stock(supplier: supplier, character: "Rellana", variants: [ { key: "default", scale: "1:6", edition: "Deluxe" } ])
      fresh = new_listing(supplier: supplier, character: "Rellana")

      expect(predecessors(fresh)).to be_empty
      expect(successors(gone)).to be_empty
    end

    it "pair a variant of the product the shop has also when it is withdrawn, but not one the shop does not have" do
      old.variants.sole.update!(status: "withdrawn")
      expect(predecessors).to be_present

      old.variants.sole.shop_variant.destroy!
      expect(predecessors).to be_empty
    end

    it "are complete only when every variant has its pair and every pair states a scale and an edition" do
      deluxe = { key: "2045", scale: "1:6", edition: "Deluxe" }
      two = closed_preorder(supplier: supplier, character: "Godfrey", variants: [ SuccessorHelpers::VARIANT, deluxe ])

      one_of_two = new_listing(supplier: supplier, character: "Godfrey")
      expect(predecessors(one_of_two).sole).to have_attributes(complete: false, unpaired: { "product" => [ "2045" ], "listing" => [] })
      one_of_two.update!(hold: "excluded")

      both = new_listing(supplier: supplier, character: "Godfrey", variants: [ { key: "9001", scale: "1:6", edition: "Regular" }, { key: "9002", scale: "1:6", edition: "Deluxe" } ])
      candidate = predecessors(both).sole
      expect(candidate).to be_complete
      expect(candidate.pairs.map { |pair| [ pair.old.variant_key, pair.new.variant_key ] }).to contain_exactly(%w[default 9001], %w[2045 9002])
      expect(candidate.product).to eq(two)
    end

    it "take a scale neither listing states as no agreement" do
      old.variants.sole.update!(scale: nil)
      fresh.variants.sole.update!(scale: nil)

      expect(predecessors.sole).to have_attributes(complete: false)
    end

    it "pair nothing where two variants of one side are alike" do
      fresh.variants.sole.update!(status: "excluded")
      listing_variant(fresh, fresh.supplier_product, { key: "a", scale: "1:6", edition: "Regular" }, 1)
      listing_variant(fresh, fresh.supplier_product, { key: "b", scale: "1:6", edition: "Regular" }, 2)

      expect(predecessors).to be_empty
    end
  end

  describe "a word against it" do
    it "is a person's refusal of the pair" do
      SuccessorCandidate.create!(prepared_product: old, successor: fresh, status: "refused", decided_by: "owner@example.com", decided_at: Time.current)

      expect(predecessors).to be_empty
      expect(successors).to be_empty
    end

    it "is a person's word that the product of the shop is another statue" do
      fresh.other_statues.create!(shopify_product_id: old.shop_product.shopify_product_id, basis: "title", decided_by: "owner@example.com")

      expect(predecessors).to be_empty
      expect(successors).to be_empty
    end

    it "is a hold on the product of the shop, or no product of the shop" do
      old.update!(hold: "paused")
      expect(predecessors).to be_empty

      old.update!(hold: nil)
      old.shop_product.shop_variants.destroy_all
      old.shop_product.destroy!
      expect(predecessors).to be_empty
    end
  end

  it "finds every candidate on either side" do
    second = closed_preorder(supplier: supplier)
    other_listing = new_listing(supplier: supplier)

    expect(predecessors.map(&:product)).to eq([ old, second ])
    expect(successors.map(&:successor)).to eq([ fresh, other_listing ])
  end

  it "costs two queries for a new listing without a closed listing of its names, loaded as the scheduled run loads it" do
    closed_in_stock(supplier: supplier, character: "Rellana")
    fresh.supplier_product.update_columns(character: "Malenia")
    loaded = PreparedProduct.includes(*Imports::Automation::Selection::PRELOAD).find(fresh.id)
    queries = []
    count = ->(*, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" }

    ActiveSupport::Notifications.subscribed(count, "sql.active_record") { expect(described_class.predecessors(loaded)).to be_empty }

    expect(queries.size).to eq(2)
  end

  it "says without a query whether a prepared product can be a new side at all" do
    loaded = PreparedProduct.includes(:shop_product, :supplier_product).find(old.id)
    queries = []
    count = ->(*, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" }

    ActiveSupport::Notifications.subscribed(count, "sql.active_record") { expect(described_class.new_side?(loaded)).to be(false) }

    expect(queries).to be_empty
  end
end
