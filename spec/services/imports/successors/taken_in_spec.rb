require "rails_helper"

# A product taken in for its stock alone as the old side of a successor
# listing (owner, 2026-12-29, #170; docs/IMPORT.md, "A product taken in for
# its stock"): what stands in for what nobody prepared.
RSpec.describe Imports::Successors::TakenIn do
  let(:supplier) { create(:fnc_supplier) }

  before { store_shop_values(editions: %w[Regular Deluxe Exclusive A B], colours: %w[Red Blue], scales: %w[1:6 1:4]) }

  def predecessors(fresh) = Imports::Successors::Rule.predecessors(fresh.reload)
  def successors(old) = Imports::Successors::Rule.successors(old.reload)
  def evidence(old, fresh) = Imports::Successors::Evidence.call(old.reload, fresh.reload)
  def said(kind, product: 1, shown: [], **card)
    OlderProductDecision.create!(shopify_product_id: "gid://shopify/Product/#{product}", kind: kind, product_title: "Made-up", vendor: "Nimbus Studio", decided_by: "owner@example.com",
                                 candidates: shown.map { |listing| { "id" => listing.external_id, "title" => listing.original_title } }, **card)
  end

  describe "the rule" do
    let(:old) { taken_in_with_preorder(supplier: supplier) }
    let(:fresh) { returned_in_stock(supplier: supplier) }

    before { old && fresh }

    it "names the product whose pre-order closed, with the pair its words give, and the other way round" do
      candidate = predecessors(fresh).sole

      expect(candidate).to have_attributes(product: old, listing: old.supplier_product, successor: fresh, known_as: "pre_order", pre_order: "title")
      expect(candidate).to be_complete
      expect(candidate.pairs.map { |pair| [ pair.old, pair.new ] }).to eq([ [ old.variants.sole, fresh.variants.sole ] ])
      expect(candidate.basis["product"]).to include("id" => old.id, "title" => "Made-up Saga - Mira | by Nimbus Studio")
      expect(successors(old).map(&:successor)).to eq([ fresh ])
      # Nothing of it was prepared: no name, no edition, no photo.
      expect(old).to have_attributes(title: nil, studio: nil, character: nil)
      expect([ old.variants.sole.edition, old.images.size ]).to eq([ nil, 0 ])
    end

    it "knows a listing that is gone, and one that was no pre-order only where it is gone or discontinued" do
      close_listing(old, :delisted)
      expect(predecessors(fresh).sole.known_as).to eq("pre_order")

      in_stock = taken_in_with_preorder(supplier: supplier, name: "Tavi", number: 2, title: "【IN-STOCK】Nimbus Studio 1:6 Tavi", closed: nil)
      in_stock.supplier_product.update!(availability: "in_stock")
      returned = returned_in_stock(supplier: supplier, name: "Tavi")
      close_listing(in_stock, :out_of_stock)
      expect(predecessors(returned)).to be_empty
      close_listing(in_stock, :discontinued)
      expect(predecessors(returned).sole.known_as).to eq("discontinued")
    end

    it "says nothing while the pre-order is open, though the in-stock listing is there already, and names the pair once it closes" do
      Product.where(id: old.supplier_product.id).update_all(availability: "preorder")
      expect([ predecessors(fresh), successors(old) ]).to eq([ [], [] ])

      close_listing(old, :out_of_stock)
      expect(predecessors(fresh).map(&:product)).to eq([ old ])
    end

    it "is asked of no product on another hold, of one a person refused, or of one that is another statue" do
      %w[paused excluded joined].each do |hold|
        old.update_columns(hold: hold)
        expect([ predecessors(fresh), successors(old) ]).to eq([ [], [] ]), hold
      end
      old.update_columns(hold: "stock_only")

      row = SuccessorCandidate.create!(prepared_product: old, successor: fresh, status: "refused", decided_by: "owner@example.com", decided_at: Time.current)
      expect(predecessors(fresh)).to be_empty
      row.destroy!
      fresh.other_statues.create!(shopify_product_id: old.shop_product.shopify_product_id, basis: "similar", decided_by: "owner@example.com")
      expect(predecessors(fresh)).to be_empty
    end

    it "names it no more once the new listing has a product of the shop" do
      fresh.create_shop_product!(shopify_product_id: "gid://shopify/Product/9", origin: "created", linked_by: "owner@example.com")
      expect([ predecessors(fresh), successors(old) ]).to eq([ [], [] ])
    end

    it "compares the studio and the character with the listing's and with the shop's title, and needs both" do
      old.supplier_product.update!(studio: nil, character: "Mira the Bold")
      expect(predecessors(fresh).map(&:product)).to eq([ old ])

      old.shop_product.update!(title: "Made-up Saga - Orrin | by Nimbus Studio")
      expect([ predecessors(fresh), successors(old) ]).to eq([ [], [] ])
      old.shop_product.update!(title: "Made-up Saga - Mira | by Zephyr Works")
      expect(predecessors(fresh)).to be_empty
    end

    # A title is the shop's word only where nobody prepared the product.
    it "does not read the shop's title of any other product" do
      old.update_columns(hold: nil)
      old.variants.sole.update!(scale: "1:6", edition: "Regular")
      expect(predecessors(fresh).map(&:product)).to eq([ old ])

      old.supplier_product.update!(studio: nil)
      expect(predecessors(fresh)).to be_empty
    end
  end

  describe "the variants" do
    def pairing(old_variants, new_variants, **listing)
      old = taken_in_with_preorder(supplier: supplier, variants: old_variants, **listing)
      fresh = returned_in_stock(supplier: supplier, variants: new_variants)
      [ predecessors(fresh).first, old, fresh ]
    end

    def words(candidate) = candidate.pairs.map { |pair| [ pair.old.shop_variant.sku, pair.new.variant_key ] }

    it "reads edition, colour and scale in the supplier's words, by code" do
      {
        { "small" => { "Version" => "Standard", "Size" => "1/6" }, "large" => { "Version" => "Deluxe", "Size" => "1/4" } } =>
          [ [ { key: "x1", scale: "1:4", edition: "Deluxe" }, { key: "x2", scale: "1:6", edition: "Regular" } ], [ [ "small", "x2" ], [ "large", "x1" ] ] ],
        { "red" => { "Colour" => "Red", "Size" => "1/6" }, "blue" => { "Colour" => "Blue", "Size" => "1/6" } } =>
          [ [ { key: "x1", scale: "1:6", edition: "Regular", color: "Blue" }, { key: "x2", scale: "1:6", edition: "Regular", color: "Red" } ], [ [ "red", "x2" ], [ "blue", "x1" ] ] ]
      }.each do |old_options, (listed, expected)|
        ApplicationRecord.transaction do
          candidate, = pairing(old_options, listed, scale: nil)
          expect([ words(candidate), candidate.complete ]).to eq([ expected, true ])
          raise ActiveRecord::Rollback
        end
      end
    end

    it "is complete only where every variant of both has its pair" do
      both = { "regular" => { "Version" => "Regular" }, "deluxe" => { "Version" => "Deluxe" } }
      regular, deluxe = { key: "x1", scale: "1:6", edition: "Regular" }, { key: "x2", scale: "1:6", edition: "Deluxe" }

      candidate, = pairing(both, [ deluxe, regular ])
      expect([ words(candidate), candidate.complete ]).to eq([ [ [ "regular", "x1" ], [ "deluxe", "x2" ] ], true ])
      SuccessorCandidate.delete_all
      expect(predecessors(returned_in_stock(supplier: supplier, variants: [ regular ])).first.complete).to be(false)
      more = returned_in_stock(supplier: supplier, variants: [ regular, deluxe, { key: "x3", scale: "1:6", edition: "Exclusive" } ])
      expect(predecessors(more).first).to have_attributes(complete: false, unpaired: { "product" => [], "listing" => [ "x3" ] })
    end

    # A letter means nothing across two listings (as for every product).
    it "tells no variant by a letter, by a word code does not read, or without its pair: a person's, not lost" do
      {
        "letters" => { "a" => { "Version" => "A" }, "b" => { "Version" => "B" } },
        "letters with a word" => { "a" => { "Version" => "Version A" }, "b" => { "Version" => "Version B" } },
        "a word nobody knows" => { "a" => { "Version" => "Blush" }, "b" => { "Version" => "Dusk" } }
      }.each do |name, variants|
        ApplicationRecord.transaction do
          candidate, old, = pairing(variants, [ { key: "x1", scale: "1:6", edition: "A" }, { key: "x2", scale: "1:6", edition: "B" } ])
          expect(candidate).to have_attributes(pairs: [], complete: false), name
          expect(described_class.new(old).variants.map(&:told?)).to eq([ false, false ]), name
          raise ActiveRecord::Rollback
        end
      end

      candidate, old, fresh = pairing({ "mira" => {} }, [ { key: "x1", scale: "1:6", edition: "Regular" } ])
      expect(candidate).to be_complete
      old.variants.sole.sources.destroy_all
      expect(predecessors(fresh).first).to have_attributes(pairs: [], complete: false)
    end

    it "is no candidate where the sizes both state are others, or both say what every variant is and none is the same" do
      { {} => { scale: "1:4", edition: "Regular" }, { "Version" => "Deluxe" } => { scale: "1:6", edition: "Regular" }, { "Version" => "A" } => { scale: "1:4", edition: "Deluxe" } }.each do |options, listed|
        ApplicationRecord.transaction do
          expect(pairing({ "mira" => options }, [ { key: "x1", **listed } ]).first).to be_nil
          raise ActiveRecord::Rollback
        end
      end
    end

    it "is a person's where a scale is missing: a missing one never agrees" do
      candidate, = pairing({ "mira" => {} }, [ { key: "x1", scale: "1:6", edition: "Regular" } ], scale: nil)
      expect(candidate).to have_attributes(pairs: [], complete: false)
    end

    it "counts a variant of the listing the shop does not have, as for every product" do
      old = taken_in_with_preorder(supplier: supplier, variants: { "regular" => { "Version" => "Regular" }, "deluxe" => { "Version" => "Deluxe" } })
      old.shop_product.shop_variants.find_by!(sku: "deluxe").destroy!
      fresh = returned_in_stock(supplier: supplier)
      expect(predecessors(fresh).sole).to have_attributes(complete: false, unpaired: { "product" => [ "old-1" ], "listing" => [] })

      # One neither the listing nor the shop has says nothing.
      old.variants.last.sources.destroy_all
      expect(predecessors(fresh).sole).to be_complete
    end

    it "proposes to a person what the option values leave no choice about, never a letter and never against a scale" do
      propose = lambda do |old_options, new_options, **listing|
        ApplicationRecord.transaction do
          candidate, old, fresh = pairing(old_options, new_options, **listing)
          rows = Admin::SuccessorPairs.new(old, fresh).rows.to_h { |row| [ row.sku, row.chosen ] }
          expect(candidate).not_to be_complete
          @proposed = rows
          raise ActiveRecord::Rollback
        end
        @proposed
      end
      new_words = ->(option, *values) { values.each_with_index.map { |value, index| { key: "x#{index}", scale: "1:6", edition: "Edition #{index}", options: { option => value } } } }

      expect(propose.call({ "one" => { "Version" => "Blush" }, "two" => { "Version" => "Dusk" } }, new_words.call("Version", "Dusk", "Blush"))).to eq("one" => "x1", "two" => "x0")
      expect(propose.call({ "one" => { "Version" => "Blush" }, "two" => { "Version" => "Dusk" } }, new_words.call("Version", "Dusk", "Night"))).to eq("one" => nil, "two" => "x0")
      expect(propose.call({ "one" => { "Version" => "A" }, "two" => { "Version" => "Version B" } }, new_words.call("Version", "A", "Version B"))).to eq("one" => nil, "two" => nil)
      # A scale the old listing states beside the option values.
      old = taken_in_with_preorder(supplier: supplier, variants: { "one" => { "Version" => "Blush" }, "two" => { "Version" => "Dusk" } })
      old.supplier_product.variants.first.update!(scale: "1:4")
      fresh = returned_in_stock(supplier: supplier, variants: new_words.call("Version", "Blush", "Dusk"))
      expect(Admin::SuccessorPairs.new(old.reload, fresh.reload).rows.to_h { |row| [ row.sku, row.chosen ] }).to eq("one" => nil, "two" => "x1")
    end
  end

  describe "the photos" do
    let(:old) { taken_in_with_preorder(supplier: supplier) }
    let(:fresh) { returned_in_stock(supplier: supplier) }

    before { old && fresh }

    it "are the shop's pictures, which agree as similar photos and never as identical ones" do
      result = evidence(old, fresh)

      expect(result).to have_attributes(identical_count: 0, similar_count: 3, carries: "similar_photos", from_shop: true)
      expect(result.to_h).to include("photos" => { "old" => 3, "new" => 3 }, "fingerprinted" => { "old" => 3, "new" => 3 }, "old_from" => "shop")
      # Named by the shop's own ID of a picture: a reading writes the rows anew.
      expect(result.to_h["similar"].map(&:first)).to all(start_with("gid://shopify/MediaImage/"))
    end

    it "are compared with approved photos of the new listing alone" do
      fresh.images.first.update!(status: "manual_review", reviewed_status: "manual_review")
      expect(evidence(old, fresh)).to have_attributes(similar_count: 2, carries: nil)
    end

    it "count once where the shop shows one twice, and not at all where it was not read" do
      ShopPicture.delete_all
      shop_pictures_of("gid://shopify/Product/1", [ "front", "front", "back", nil ])
      expect(evidence(old, fresh).to_h).to include("photos" => { "old" => 3, "new" => 3 }, "fingerprinted" => { "old" => 2, "new" => 3 }, "carries" => nil)
    end

    it "say nothing where the shop shows one alike of another product, or another prepared product has one" do
      shop_pictures_of("gid://shopify/Product/7", %w[front])
      expect(evidence(old, fresh)).to have_attributes(similar_count: 2, shared_similar: 1)

      ShopPicture.where(shopify_product_id: "gid://shopify/Product/7").delete_all
      closed_preorder(supplier: supplier, character: "Orrin", files: %w[other], prints: { "other" => saved_again("back", bits: 1) })
      expect(evidence(old, fresh)).to have_attributes(similar_count: 2, shared_similar: 1)
    end

    it "are read for no other product, whose evidence says nothing of the shop" do
      shop_pictures_of("gid://shopify/Product/7", %w[tower])
      other = closed_preorder(supplier: supplier, character: "Orrin", files: %w[tower wall])
      result = evidence(other, returned_in_stock(supplier: supplier, name: "Orrin", files: %w[tower wall]))

      expect(result).to have_attributes(identical_count: 2, from_shop: false)
      expect(result.to_h).not_to have_key("old_from")
    end
  end

  describe "what a person said on \"Shop inventory\"" do
    let(:old) { taken_in_with_preorder(supplier: supplier) }
    let(:fresh) { returned_in_stock(supplier: supplier) }
    let(:listing) { fresh.supplier_product }

    def against = described_class.new(old).against(listing)

    it "speaks against the pair where the page showed the new listing and they chose another one, or none" do
      chosen = { supplier: supplier, card_external_id: old.supplier_product.external_id, card_title: "x" }
      expect(against).to eq([])

      said("card", shown: [ old.supplier_product ], **chosen)
      expect(against).to eq([])
      said("card", shown: [ old.supplier_product, listing ], **chosen)
      expect(against).to eq([ "chose_another" ])
      said("none", shown: [ listing ])
      expect(against).to eq([ "said_not_listed" ])
      said("left_out")
      expect(against).to eq([ "left_out" ])
      said("taken_back")
      expect(against).to eq([])
      said("card", shown: [ listing ], supplier: supplier, card_external_id: listing.external_id, card_title: "x")
      expect(against).to eq([])
    end

    it "speaks against it where the new listing was chosen, or asked for, for another product" do
      word = { supplier: supplier, card_external_id: listing.external_id, card_title: "x" }
      said("card", product: 7, **word)
      expect(against).to eq([ "chosen_elsewhere" ])
      said("taken_back", product: 7)
      expect(against).to eq([])

      ask = StockTakeIn.create!(shopify_product_id: "gid://shopify/Product/8", supplier: supplier, card_external_id: listing.external_id, product_title: "x", state: "read", requested_by: "owner@example.com", requested_at: Time.current, finished_at: Time.current)
      expect(against).to eq([ "chosen_elsewhere" ])
      ask.update!(state: "refused", problem: "busy")
      expect(against).to eq([])
    end
  end
end
