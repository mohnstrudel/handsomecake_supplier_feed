require "rails_helper"

# The requirement of #170 (owner, 2026-12-29): the pre-order of a product
# that was taken in for its stock closes, the supplier lists the statue
# again as in stock under a new URL, and the product follows that listing:
# by itself where the rule, one kind of evidence and the switch allow it,
# otherwise by a person who says which variant is which. The new listing goes
# through the preparation as in production; the shop is the stand-in.
RSpec.describe "The successor listing of a product taken in for its stock" do
  let(:supplier) { create(:fnc_supplier) }
  let(:by) { "owner@example.com" }
  let(:automatic) { Imports::Successors::AUTOMATIC }
  let(:files) { {} }

  attr_reader :shop

  around { |example| travel_to(Time.utc(2026, 12, 29, 9, 30)) { with_env(TakeInHelpers::SHOP_ENV) { example.run } } }

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Made-up Saga")
    stub_openai_pipeline
  end

  # Taken in with its open pre-order, in the stand-in shop with these units, and taken over with these of the owner's own.
  def kept(units, own: {}, take: true, **options)
    old = taken_in_with_preorder(supplier: supplier, closed: nil, **options)
    @shop = WritableShop.new(self, products: [ in_shop(old, units) ])
    Shopify::ReferenceSync.call(client: shopify_client)
    store_shop_values(editions: %w[Regular Deluxe A B], colours: %w[Red Blue])
    read_waiting
    take_over(old, own: own) if take
    travel(1.hour)
    shop.mutations.clear
    old.reload
  end

  def returned(name: "Mira", title: "【IN STOCK】Nimbus Studio #{name} 1/6", photos: %w[front back side], variants: [ {} ], **attributes)
    listing = supplier_listing(supplier: supplier, original_title: title, studio: "Nimbus Studio", character: name, franchise: "Made-up Saga", scale: "1:6", availability: "in_stock",
                               last_scraped_at: Time.current, images: photos.size, variants: variants, **attributes)
    listing.images.order(:position).zip(photos).each { |image, bytes| files[image.id] = bytes }
    listing
  end

  def run(listing, join: true) = with_env("IMPORT_JOIN_SUCCESSORS" => join.to_s) { prepare(listing, workspaces: workspaces_with(files: files)) }.prepared
  def candidate = SuccessorCandidate.sole
  def decisions(prepared, who: by) = Imports::Decisions.new(prepared.reload, by: who)
  def reading = ->(ids) { Product.where(id: ids).update_all(last_scraped_at: Time.current) && [] }
  def supply(prepared) = Stock::Supply.new.for(prepared.shop_product.shop_variants.map(&:prepared_variant)).values.sole
  def due(prepared, join: true) = with_env("IMPORT_JOIN_SUCCESSORS" => join.to_s) { Imports::Pipeline.new(prepared.reload).due_step }

  # What a join changes and an undo puts back; what neither may touch.
  def snapshot(prepared)
    prepared.reload
    { hold: [ prepared.hold, prepared.hold_note, prepared.title, prepared.state ], sources: prepared.sources.order(:role, :id).map { |source| [ source.product_id, source.role ] },
      variants: prepared.variants.order(:id).map { |row| [ row.id, row.variant_key, row.name, row.scale, row.status, row.base_source&.product_variant_id ] } }
  end

  def kept_rows = [ ShopProduct, ShopVariant, StockEntry, Purchase ].map { |table| table.order(:id).map(&:attributes) }

  describe "by itself" do
    it "follows the in-stock listing: stock, own units and ledger go on, nothing is prepared, and no model is asked to compare" do
      old = kept({ "mira" => 2 })
      shop.sell("mira", 2)
      close_listing(old)
      before = kept_rows
      fresh = run(returned)

      expect(candidate).to have_attributes(status: "joined", carried_by: "same_title", decided_by: automatic, prepared_product: old, successor: fresh)
      expect(kept_rows).to eq(before)
      expect(old.reload).to have_attributes(hold: "stock_only", supplier_product: candidate.product, title: nil, state: "new")
      expect(old.steps).to be_empty
      expect(old.shop_product.shop_variants.sole.prepared_variant.base_source.product_variant.product).to eq(candidate.product)
      expect([ fresh.reload.hold, fresh.shop_product ]).to eq([ "joined", nil ])
      expect(asked).not_to include("listing_comparison")
      expect(Imports::Pipeline.new(old).due_step).to be_nil

      # Two were on offer and are sold: the rule refills from the new listing, as it had before the pre-order closed.
      expect(supply(old).kind).to eq(:can_deliver)
      set_place(old, WarehousePlaceHelpers::IN_PRODUCTION)
      expect(maintain(old, reader: reading).status).to eq("done")
      expect(shop.mutations.map(&:first)).to eq(%w[SetStock SetMetafields])
      expect(shop.stock_of("mira")).to eq(2)
      variant = ShopVariant.sole
      expect([ variant.purchased, variant.offered, variant.stock_entries.pluck(:reason) ]).to eq([ 0, 4, %w[take_over refill] ])
      expect(place_of(old)).to eq(WarehousePlaceHelpers::RELEASED)
    end

    it "goes through a whole cycle with the new listing: sold, refilled, bought, sold out, back again, and no count jumps" do
      old = kept({ "mira" => 2 })
      close_listing(old)
      run(returned)
      counts = -> { ShopVariant.sole.then { |variant| [ shop.stock_of("mira"), variant.offered, variant.purchased, Stock::Status.rows.sole.decision.sold ] } }
      step = lambda do |sold: 0|
        travel(1.hour)
        shop.sell("mira", sold) if sold.positive?
        maintain(old, reader: reading)
        counts.call
      end

      expect(step.call).to eq([ 2, 2, 0, 0 ])
      expect(step.call(sold: 1)).to eq([ 1, 2, 0, 1 ])
      expect(step.call(sold: 1)).to eq([ 2, 4, 0, 2 ])
      candidate.product.update!(availability: "out_of_stock")
      expect(step.call).to eq([ 0, 2, 0, 2 ])
      travel(1.day) # a purchase counts from the day after the take-over
      decisions(old).record_purchase(ShopVariant.sole, quantity: 5, purchased_on: Date.current)
      expect(step.call).to eq([ 3, 5, 5, 2 ])
      expect(step.call(sold: 3)).to eq([ 0, 5, 5, 5 ])
      candidate.product.update!(availability: "in_stock")
      expect(step.call).to eq([ 2, 7, 5, 5 ])
    end

    it "keeps the owner's own units first" do
      old = kept({ "mira" => 3 }, own: { "mira" => 3 })
      close_listing(old)
      run(returned)

      expect(maintain(old, reader: reading).status).to be_in(%w[done nothing_to_do])
      expect(shop.stock_of("mira")).to eq(3)
      expect(ShopVariant.sole.purchased).to eq(3)
    end

    it "rests on the shop's pictures where the title says nothing, and never on fewer than three" do
      quiet = "【IN STOCK】Nimbus Studio 1/6"
      old = kept({ "mira" => 2 })
      close_listing(old)
      fresh = run(returned(title: quiet, photos: %w[front back other]))
      expect(candidate).to have_attributes(status: "open", reasons: %w[photos_do_not_carry not_asked], answer: nil)
      expect([ fresh.reload.shop_product, codes(fresh.steps.find_by(name: "successor").reasons("stop")) ]).to eq([ nil, [ "successor_undecided" ] ])
      expect(asked).not_to include("listing_comparison")
      # Nor does it wait for one while the model work is off.
      fresh.steps.find_by(name: "successor").update!(input_fingerprint: nil)
      with_env("IMPORT_JOIN_SUCCESSORS" => "true") { prepare(fresh, model: false) }
      expect(fresh.steps.find_by(name: "successor")).to have_attributes(status: "succeeded", blocked_reason: nil)

      # The third picture is read: the next run joins.
      ShopPicture.find_by!(position: 3).update!(fingerprint: saved_again("other").to_s)
      expect(due(fresh)).to eq("successor")
      run(fresh)
      expect(candidate.reload).to have_attributes(status: "joined", carried_by: "similar_photos")
    end

    it "joins no listing that was no pre-order without the same title and a picture that agrees" do
      old = kept({ "mira" => 2 }, title: "【IN-STOCK】Nimbus Studio 1:6 Mira")
      old.supplier_product.update!(availability: "in_stock")
      close_listing(old)
      ShopPicture.delete_all
      run(returned)

      expect(candidate).to have_attributes(status: "open", reasons: %w[photos_do_not_carry shop_pictures_unread not_asked title_and_photo_needed])
      expect(candidate.holds_stock?).to be(false)
    end

    it "waits for a person where the owner did not switch it on, a word is left on one title, or somebody is at the product" do
      old = kept({ "mira" => 2 })
      close_listing(old)
      fresh = run(returned, join: false)
      expect(candidate).to have_attributes(status: "open", reasons: %w[switch_off])

      SuccessorCandidate.delete_all
      fresh.supplier_product.update!(original_title: "【IN STOCK】Nimbus Studio Mira Deluxe 1/6")
      run(fresh)
      expect(candidate.reasons).to eq(%w[title_differs])

      SuccessorCandidate.delete_all
      fresh.supplier_product.update!(original_title: "【IN STOCK】Nimbus Studio Mira 1/6")
      allow(Imports::Automation).to receive(:person_at?).and_return(true)
      run(fresh)
      expect(candidate.reload.status).to eq("open")
      expect(fresh.reload.steps.find_by(name: "successor")).to have_attributes(status: "blocked", blocked_reason: "successor_busy")
    end

    it "asks a person where somebody's word on \"Shop inventory\" is against it, and is due again once that is taken back" do
      old = kept({ "mira" => 2 })
      close_listing(old)
      listing = returned
      word = { shopify_product_id: "gid://shopify/Product/1", product_title: "x", vendor: "Nimbus Studio", decided_by: by }
      OlderProductDecision.create!(kind: "card", supplier: supplier, card_external_id: old.supplier_product.external_id, card_title: "x",
                                   candidates: [ { "id" => listing.external_id, "title" => listing.original_title } ], **word)
      fresh = run(listing)
      expect(candidate).to have_attributes(status: "open", reasons: %w[chose_another])
      expect(due(fresh)).not_to eq("successor")
      expect { decisions(old, who: automatic).join_successor(candidate, carried_by: "same_title") }.to raise_error(Imports::Error, /chose_another/)

      OlderProductDecision.create!(kind: "taken_back", **word)
      expect(due(fresh)).to eq("successor")
      run(fresh)
      expect(candidate.reload.status).to eq("joined")
    end

    it "asks a person where two products of the shop fit, or two new listings do" do
      old = kept({ "mira" => 2 })
      close_listing(old)
      taken_in_with_preorder(supplier: supplier, number: 2, variants: { "mira-2" => {} }, pictures: [])
      run(returned)
      expect(SuccessorCandidate.pluck(:status, :reasons)).to eq([ [ "open", %w[several_candidates] ] ] * 2)

      SuccessorCandidate.delete_all
      Imports::Decisions.new(ShopProduct.find_by!(shopify_product_id: "gid://shopify/Product/2").prepared_product, by: by).unlink_shop_product
      second = returned(title: "【IN STOCK】Nimbus Studio Mira 1/6")
      Imports::Intake.call(second).tap { |prepared| create(:prepared_variant, prepared_product: prepared, variant_key: "default", scale: "1:6", edition: "Regular") }
      run(returned(photos: %w[front]))
      expect(candidate.reasons).to include("several_successors")
    end

    it "is due again once the supplier's words for one of its variants are others: the pair was read from them" do
      old = kept({ "mira" => 2 })
      close_listing(old)
      fresh = run(returned, join: false)
      expect(due(fresh, join: false)).not_to eq("successor")

      old.supplier_product.variants.sole.update!(options: { "Version" => "Version B" })
      expect(due(fresh, join: false)).to eq("successor")
      run(fresh)
      expect(candidate.reload).to have_attributes(status: "open", reasons: %w[incomplete])
    end

    # The pictures agree each time, as those of one series or one group do: they never say which version it is.
    {
      "another edition" => { variants: [ { options: { "Version" => "Deluxe" } } ] },
      "another edition in the title" => { title: "【IN STOCK】Nimbus Studio Mira EX 1/6" },
      "another scale" => { title: "【IN STOCK】Nimbus Studio Mira 1/4", scale: "1:4" },
      "one scale more" => { variants: [ { scale: "1:6", options: { "Scale" => "1/6" } }, { scale: "1:4", options: { "Scale" => "1/4" } } ] },
      "a second statue of the character" => { title: "【IN STOCK】Nimbus Studio Mira 2.0 1/6" },
      "a bust" => { title: "【IN STOCK】Nimbus Studio Mira Bust 1/6" },
      "another character with one name word" => { name: "Mira Vale" },
      "that character beside her" => { title: "【IN STOCK】Nimbus Studio Mira & Tavi 1/6" },
      "another studio" => { title: "【IN STOCK】Vale Studio Mira 1/6", studio: "Vale Studio" }
    }.each do |what, listed|
      it "never joins #{what}, whatever the pictures say" do
        old = kept({ "mira" => 2 })
        close_listing(old)
        fresh = run(returned(**listed))
        expect(Imports::Successors::Evidence.call(old.reload, fresh.reload).carries).to eq("similar_photos")
        expect(SuccessorCandidate.pluck(:status)).to be_in([ [], [ "open" ] ])
        expect(old.reload.supplier_product.original_title).to include("PRE-ORDER")
      end
    end

    it "never joins one of two characters who share a name word, with the group photo of both" do
      old = kept({ "mira" => 2 }, name: "Mira Vale", variants: { "mira" => {} })
      close_listing(old)
      run(returned(name: "Tavi Vale"))
      expect(SuccessorCandidate.count).to eq(0)
    end

    # A product the import prepared beside one taken in: the same rule for both.
    it "asks a person where a product of the import fits as well" do
      old = kept({ "mira" => 2 })
      close_listing(old)
      closed_preorder(supplier: supplier, studio: "Nimbus Studio", character: "Mira", title: "【PRE-ORDER】Nimbus Studio 1:6 Mira", files: %w[tower])
      run(returned)
      expect(SuccessorCandidate.pluck(:reasons)).to all(eq(%w[several_candidates]))
    end
  end

  describe "the listing that was there before the pre-order closed" do
    it "is prepared as a product of its own until then, not created beside the shop's, and is due once the pre-order closes" do
      old = kept({ "mira" => 2 })
      fresh = run(returned)
      expect(SuccessorCandidate.count).to eq(0)
      expect(fresh.state).to be_in(%w[ready review])
      # Without a proposal the shop's own product stops the creation.
      push = Shopify::Push.new(by: by, client: shopify_client, seal: Seal::Client.new(token: nil)).call(fresh)
      expect(push.problems.map { |problem| problem["code"] }).to include("similar_in_shop")

      close_listing(old)
      expect(due(fresh)).to eq("successor")
      run(fresh)
      expect(candidate.status).to eq("joined")
      expect([ fresh.reload.hold, ShopProduct.count ]).to eq([ "joined", 1 ])
    end

    it "is no successor once it is a product of the shop itself: two products are put together there" do
      old = kept({ "mira" => 2 })
      fresh = run(returned)
      fresh.create_shop_product!(shopify_product_id: "gid://shopify/Product/9", origin: "created", linked_by: by)
      close_listing(old)
      run(fresh)
      expect(SuccessorCandidate.count).to eq(0)
      expect(supply(old)).to have_attributes(kind: :closed, successor_proposed: false)
    end

    # As a draft the import created, or linked by a person to a product the shop had, active or not.
    %w[created existing].each do |origin|
      it "ends the proposal once it is a product of the shop itself (#{origin}): it holds nothing back, and cannot be joined" do
        old = kept({ "mira" => 2 })
        close_listing(old)
        fresh = run(returned, join: false)
        expect(supply(old).successor_proposed).to be(true)
        if origin == "existing"
          decisions(fresh).link_shop_product("gid://shopify/Product/9")
        else
          fresh.create_shop_product!(shopify_product_id: "gid://shopify/Product/9", origin: "created", linked_by: by)
          Imports::Successors::Lapse.sweep(by: by)
        end

        expect(candidate).to have_attributes(status: "lapsed", lapse_reason: "listing_in_shop")
        expect { decisions(old).join_successor(candidate, choices: { ShopVariant.sole.prepared_variant_id.to_s => "x" }) }.to raise_error(Imports::Error)
        maintain(old, reader: reading)
        expect([ shop.stock_of("mira"), old.reload.supplier_product.id ]).to eq([ 0, candidate.former_product_id ])
        run(fresh)
        expect(candidate.reload.status).to eq("lapsed")
      end
    end
  end

  describe "a hold or a lost link" do
    { "pause" => "listing_paused", "exclude" => "listing_excluded" }.each do |word, reason|
      it "ends the proposal where a person #{word}s the new listing: the stock follows the rule again" do
        old = kept({ "mira" => 2 })
        close_listing(old)
        fresh = run(returned, join: false)
        decisions(fresh).public_send(word)

        expect(candidate).to have_attributes(status: "lapsed", lapse_reason: reason)
        run(fresh)
        expect(candidate.reload.status).to eq("lapsed")
        maintain(old, reader: reading)
        expect(shop.stock_of("mira")).to eq(0)
        # The product taken in has nothing a pause or an exclusion could stop.
        expect { decisions(old).public_send(word) }.to raise_error(Imports::Error, /nothing to #{word}/)
      end
    end

    it "ends it where the link to the shop is taken back, and proposes nothing without one" do
      old = kept({ "mira" => 2 }, take: false)
      close_listing(old)
      fresh = run(returned, join: false)
      decisions(old).unlink_shop_product
      expect(candidate).to have_attributes(status: "lapsed", lapse_reason: "product_unlinked")
      run(fresh)
      expect(candidate.reload.status).to eq("lapsed")
    end

    it "is undone after the link was taken back, and not once the product was taken in again with the new listing" do
      old = kept({ "mira" => 2 }, take: false)
      close_listing(old)
      before = snapshot(old)
      run(returned)
      decisions(old).unlink_shop_product
      ActiveRecord::Base.transaction do
        decisions(old).undo_join(candidate)
        expect(snapshot(old)).to eq(before)
        raise ActiveRecord::Rollback
      end

      decisions(old).take_in_for_stock("gid://shopify/Product/1", title: "Made-up Saga - Mira | by Nimbus Studio", pairs: [ { id: "gid://shopify/ProductVariant/100", item: "gid://shopify/InventoryItem/100", sku: "mira", key: candidate.product.variants.sole.variant_key } ])
      expect { decisions(old).undo_join(candidate.reload) }.to raise_error(Imports::Error, /taken in again/)
      expect(supply(old).kind).to eq(:can_deliver)
    end
  end

  describe "the stock while a successor is proposed" do
    it "stays for a pre-order that closed, until a person decided, and no longer" do
      old = kept({ "mira" => 2 })
      close_listing(old)
      expect(supply(old).successor_proposed).to be(false)
      fresh = run(returned, join: false)

      expect(supply(old)).to have_attributes(kind: :closed, successor_proposed: true)
      maintain(old, reader: reading)
      expect(shop.stock_of("mira")).to eq(2)

      # Its hold ends no proposal: only a pause, an exclusion or a join of either side does.
      expect(Imports::Successors::Lapse.sweep(by: by)).to have_attributes(lapsed: [], standing: 1)

      decisions(old).refuse_successor(candidate)
      expect(supply(old).successor_proposed).to be(false)
      maintain(old, reader: reading)
      expect(shop.stock_of("mira")).to eq(0)
      expect(Imports::Successors::Rule.predecessors(fresh.reload)).to be_empty
    end

    # A product the import prepared would have no proposal without a pair of variants, and its stock would follow the rule.
    it "stays without one pair of variants only where the title is the same or a picture agrees" do
      old = kept({ "mira" => 2 }, variants: { "mira" => { "Version" => "A" } })
      close_listing(old)
      run(returned(title: "【IN STOCK】Nimbus Studio Mira Bust 1/6", photos: %w[one two three]), join: false)
      expect(candidate.basis["pairs"]).to eq([])
      expect(supply(old)).to have_attributes(kind: :closed, successor_proposed: false, detail: include("neither the title nor a photo of the two agrees"))
      maintain(old, reader: reading)
      expect(shop.stock_of("mira")).to eq(0)

      evidence = candidate.evidence
      candidate.update!(evidence: evidence.merge("similar" => [ [ 1, 2, 3 ] ]))
      expect(supply(old).successor_proposed).to be(true)
      candidate.update!(evidence: evidence.merge("title" => { "carries" => true }))
      expect(supply(old).successor_proposed).to be(true)
      # With a pair of variants a pre-order's proposal holds, as for every product.
      candidate.update!(evidence: evidence, basis: candidate.basis.merge("pairs" => [ {} ]))
      expect(supply(old).successor_proposed).to be(true)
    end

    it "stays for a listing that was no pre-order only where a picture of the shop agrees" do
      old = kept({ "mira" => 2 }, title: "【IN-STOCK】Nimbus Studio 1:6 Mira")
      old.supplier_product.update!(availability: "in_stock")
      close_listing(old)
      run(returned(photos: %w[front other]), join: false)
      expect(supply(old).successor_proposed).to be(true)

      candidate.update!(evidence: candidate.evidence.merge("similar" => []))
      expect(supply(old).successor_proposed).to be(false)
    end
  end

  describe "a person's join" do
    let(:old) { kept({ "one" => 2, "two" => 2 }, variants: { "one" => { "Version" => "A" }, "two" => { "Version" => "B" } }) }
    let(:fresh) { returned_in_stock(supplier: supplier, variants: [ { key: "x1", scale: "1:6", edition: "Regular", options: { "Version" => "A" } }, { key: "x2", scale: "1:6", edition: "Deluxe", options: { "Version" => "B" } } ]) }
    let(:row) { SuccessorCandidate.create!(prepared_product: old, successor: fresh, product: fresh.supplier_product, former_product: old.supplier_product) }

    before do
      close_listing(old)
      row
    end

    def prepared_key(sku) = ShopVariant.find_by!(sku: sku).prepared_variant.variant_key
    def prepared_id(sku) = ShopVariant.find_by!(sku: sku).prepared_variant_id
    def join(**pairs) = decisions(old).join_successor(row, choices: pairs.to_h { |sku, key| [ prepared_id(sku.to_s).to_s, key ] })
    def follows(sku) = ShopVariant.find_by!(sku: sku).prepared_variant.supplier_variant&.then { |listed| [ listed.product_id, listed.variant_key ] }

    it "needs a word for every variant of the shop, and none twice; until then nothing changes" do
      before = [ snapshot(old), snapshot(fresh), kept_rows ]
      {
        {} => /Say for each variant/, { one: "x1" } => /Say for each variant/, { one: "x1", two: "" } => /Say for each variant/, { one: "x1", two: "x1" } => /the same variant of the new listing twice/,
        { one: "x1", two: "x9" } => /changed in the meantime/, { one: "stays", two: "stays" } => /nothing to join/
      }.each { |pairs, message| expect { join(**pairs) }.to raise_error(Imports::Error, message), pairs.inspect }
      expect { decisions(old).join_successor(row) }.to raise_error(Imports::Error, /Say for each variant/)
      expect([ snapshot(old), snapshot(fresh), kept_rows, row.reload.status ]).to eq([ *before, "open" ])
    end

    it "pairs them as the person said, across the letters, and moves nothing else" do
      before = kept_rows
      join(one: "x2", two: "x1")

      expect([ follows("one"), follows("two") ]).to eq([ [ row.product_id, "x2" ], [ row.product_id, "x1" ] ])
      expect(kept_rows).to eq(before)
      expect([ row.reload.carried_by, old.reload.hold, old.steps.count ]).to eq([ "person", "stock_only", 0 ])
    end

    it "leaves one that is none of them with the old listing: own units, otherwise 0" do
      join(one: "x2", two: "stays")
      expect([ follows("one"), follows("two").first ]).to eq([ [ row.product_id, "x2" ], row.former_product_id ])

      maintain(old, reader: reading)
      expect([ shop.stock_of("one"), shop.stock_of("two") ]).to eq([ 2, 0 ])
    end

    # With the new listing, which is open, it would be "not paired", its stock would stay, and nobody would ever pair it.
    it "leaves one that had lost its pair with the old listing too, and one that loses it afterwards" do
      [ -> { }, -> { ShopVariant.find_by!(sku: "two").prepared_variant.sources.destroy_all } ].each_with_index do |later, index|
        ActiveRecord::Base.transaction do
          ShopVariant.find_by!(sku: "two").prepared_variant.sources.destroy_all if index.zero?
          join(one: "x1", two: "stays")
          later.call
          expect(follows("two")).to be_nil
          expect(Stock::SupplierCheck.managed_listings).to contain_exactly(row.product_id, row.former_product_id)
          expect(Stock::Status.rows.to_h { |found| [ found.sku, [ found.supplier.kind, found.supplier.listings, found.dropped? ] ] })
            .to eq("one" => [ :can_deliver, [ row.product_id ], false ], "two" => [ :closed, [ row.former_product_id ], false ])
          expect(Stock::Status.may_lower(ShopVariant.managed).map(&:sku)).to include("two")
          raise ActiveRecord::Rollback
        end
      end

      ShopVariant.find_by!(sku: "two").prepared_variant.sources.destroy_all
      join(one: "x1", two: "stays")
      travel(1.day)
      decisions(old).record_purchase(ShopVariant.find_by!(sku: "two"), quantity: 1, purchased_on: Date.current)
      expect(OlderProducts::PairAgain.call(by: Imports::Automation::BY)).to eq(0)
      maintain(old, reader: reading)
      expect([ shop.stock_of("one"), shop.stock_of("two") ]).to eq([ 2, 1 ])
    end

    # The shop has one warehouse location for the whole product.
    it "does not let one that stays keep \"Released in China\" back, unless its listing takes pre-orders again" do
      former = row.former_product
      former.variants.find_by!(variant_key: "old-1").update!(availability: "preorder", options: { "Version" => "B (Pre-Order)" })
      join(one: "x2", two: "stays")
      expect(Imports::GoodsArrived.of([ old.id ])).to have_key(old.id)

      former.update!(availability: "out_of_stock")
      expect(Imports::GoodsArrived.of([ old.id ])).to have_key(old.id)
      former.update!(availability: "preorder")
      expect(Imports::GoodsArrived.of([ old.id ])).to be_empty
    end

    it "lets a person pair one that stayed with the new listing after all; released, it follows the old listing again, and the undo takes it back" do
      before = snapshot(old)
      join(one: "x1", two: "stays")
      two = ShopVariant.find_by!(sku: "two")
      decisions(old).release_pair(two)
      expect(OlderProducts::PairAgain.new(old.reload).left?(two.reload)).to be(true)
      decisions(old).pair_again(two, key: "x2")
      expect([ follows("two"), OlderProducts::PairAgain.new(old.reload).left?(two.reload) ]).to eq([ [ row.product_id, "x2" ], false ])

      # Where the supplier takes the row away, it waits for a person like every other: it is that listing's, which is open.
      ActiveRecord::Base.transaction do
        two.reload.prepared_variant.sources.destroy_all
        expect(Stock::Status.rows.detect { |found| found.sku == "two" }).to have_attributes(dropped?: true)
        raise ActiveRecord::Rollback
      end

      # Released, also a second time, it is the old listing's: with the new one its two units would stay for good.
      2.times do |round|
        decisions(old).pair_again(two.reload, key: "x2") if round == 1
        expect(OlderProducts::PairAgain.new(old.reload).left_once_released?(two.reload, two.prepared_variant.supplier_variant)).to be(true)
        decisions(old).release_pair(two)
        expect([ follows("two"), prepared_key("two") ]).to eq([ nil, "former:#{row.former_product_id}:old-1" ])
        expect(Stock::Status.rows.detect { |found| found.sku == "two" }).to have_attributes(dropped?: false, supplier: have_attributes(kind: :closed, listings: [ row.former_product_id ]))
      end
      expect(OlderProducts::PairAgain.call(by: Imports::Automation::BY)).to eq(0)

      decisions(old).undo_join(row.reload)
      expect(snapshot(old)).to eq(before)
    end

    it "is undone after a sale, a purchase and a refill: the pairs go back, the ledger stays, and the stock follows the old listing" do
      before = [ snapshot(old), snapshot(fresh) ]
      join(one: "x2", two: "x1")
      shop.sell("one", 2)
      maintain(old, reader: reading)
      travel(1.day)
      decisions(old).record_purchase(ShopVariant.find_by!(sku: "two"), quantity: 3, purchased_on: Date.current)
      maintain(old, reader: reading)
      expect([ shop.stock_of("one"), shop.stock_of("two") ]).to eq([ 2, 3 ])
      since = kept_rows

      decisions(old).undo_join(row.reload)
      expect([ snapshot(old), snapshot(fresh) ]).to eq(before)
      expect(kept_rows).to eq(since)

      travel(1.hour)
      maintain(old, reader: reading)
      expect([ shop.stock_of("one"), shop.stock_of("two") ]).to eq([ 0, 3 ])
      expect(ShopVariant.order(:sku).map { |variant| [ variant.sku, variant.offered, variant.purchased ] }).to eq([ [ "one", 2, 0 ], [ "two", 3, 3 ] ])
    end

    it "is undone after a wrong pair was released and made again the other way round" do
      before = [ snapshot(old), snapshot(fresh), kept_rows ]
      join(one: "x1", two: "x2")
      %w[one two].each { |sku| decisions(old).release_pair(ShopVariant.find_by!(sku: sku)) }
      expect(OlderProducts::PairAgain.new(old.reload).free.map(&:variant_key)).to eq(%w[x1 x2])
      expect(OlderProducts::PairAgain.call(by: Imports::Automation::BY)).to eq(0)
      decisions(old).pair_again(ShopVariant.find_by!(sku: "one"), key: "x2")
      expect(OlderProducts::PairAgain.new(old.reload).free.map(&:variant_key)).to eq(%w[x1])
      decisions(old).pair_again(ShopVariant.find_by!(sku: "two"), key: "x1")
      expect([ follows("one"), follows("two") ]).to eq([ [ row.product_id, "x2" ], [ row.product_id, "x1" ] ])

      decisions(old).undo_join(row.reload)
      expect([ snapshot(old), snapshot(fresh), kept_rows ]).to eq(before)
    end

    it "is left behind by a second join as it was, follows the listing it stayed with, and that join is undone exactly, too" do
      join(one: "x1", two: "stays")
      second = row.product
      close_listing(old.reload)
      third = run(returned(variants: [ { name: "Odd", options: { "Version" => "Odd" } }, { name: "Odder", options: { "Version" => "Odder" } } ]), join: false)
      again = SuccessorCandidate.open.sole
      z1, z2 = third.supplier_product.variants.order(:position).map(&:variant_key)
      expect([ again.former_product, again.product ]).to eq([ second, third.supplier_product ])
      before = snapshot(old)

      decisions(old).join_successor(again, choices: { prepared_id("one").to_s => z1, prepared_id("two").to_s => "stays" })
      expect([ follows("one"), prepared_key("two") ]).to eq([ [ again.product_id, z1 ], "former:#{row.former_product_id}:old-1" ])
      expect(Stock::Status.rows.to_h { |found| [ found.sku, found.supplier.listings ] }).to eq("one" => [ again.product_id ], "two" => [ row.former_product_id ])
      decisions(old).release_pair(ShopVariant.find_by!(sku: "two"))
      decisions(old).pair_again(ShopVariant.find_by!(sku: "two"), key: z2)
      expect(follows("two")).to eq([ again.product_id, z2 ])
      decisions(old).release_pair(ShopVariant.find_by!(sku: "two"))
      expect(prepared_key("two")).to eq("former:#{row.former_product_id}:old-1")

      decisions(old).undo_join(again.reload)
      expect(snapshot(old)).to eq(before)
    end

    it "is undone where the closed listing lost the variant of one that stayed: that one has no pair, as without the join" do
      join(one: "x1", two: "stays")
      row.former_product.variants.find_by!(variant_key: "old-1").destroy!
      decisions(old).pair_again(ShopVariant.find_by!(sku: "two"), key: "x2")
      decisions(old).undo_join(row.reload)
      expect([ follows("one").first, follows("two"), prepared_key("two") ]).to eq([ row.former_product_id, nil, "old-1" ])
      expect(Stock::Status.rows.map { |found| found.supplier.kind }).to eq(%i[closed closed])
    end

    it "is undone exactly, by a person, also where a variant had lost its pair before" do
      ShopVariant.find_by!(sku: "two").prepared_variant.sources.destroy_all
      before = [ snapshot(old), snapshot(fresh), kept_rows ]
      join(one: "x2", two: "x1")
      expect(snapshot(old)).not_to eq(before.first)

      decisions(old).undo_join(row.reload)
      expect([ snapshot(old), snapshot(fresh), kept_rows ]).to eq(before)
      expect(row.reload.status).to eq("refused")
    end

    # Left active it would count as a version of the product: at the next closing, and for "Released in China".
    it "withdraws a version of the old listing the shop does not have, and the undo brings it back" do
      ShopVariant.find_by!(sku: "two").tap { |variant| StockEntry.where(shop_variant: variant).delete_all }.delete
      before = snapshot(old)
      join(one: "x2")
      expect(old.variants.reload.map(&:status)).to eq(%w[active withdrawn])
      expect(Imports::Successors::TakenIn.new(old.reload).variants.map(&:variant_key)).to eq([ "x2" ])

      decisions(old).undo_join(row.reload)
      expect(snapshot(old)).to eq(before)
    end

    # Nothing prepares the product, so nothing else would pair it again (#51).
    it "makes a pair the supplier's page lost for a while again, as the join made it" do
      join(one: "x2", two: "x1")
      listing = row.product
      again = listing.variants.find_by!(variant_key: "x2").dup
      listing.variants.find_by!(variant_key: "x2").destroy!
      expect(follows("one")).to be_nil
      again.save!

      expect(OlderProducts::PairAgain.call(by: Imports::Automation::BY)).to eq(1)
      expect(follows("one")).to eq([ listing.id, "x2" ])
    end

    it "is refused while the product is on another hold" do
      old.update_columns(hold: "paused")
      expect { join(one: "x2", two: "x1") }.to raise_error(Imports::Error, /on hold/)
    end
  end
end
