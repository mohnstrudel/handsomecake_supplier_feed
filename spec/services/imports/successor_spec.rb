require "rails_helper"

# The requirement of #20: a pre-order that is offered as in stock under a
# new URL joins the product of the shop it was sold as, by itself where the
# rule and the evidence agree, otherwise by a person's decision; never a
# second product (docs/IMPORT.md, "A successor listing"). Both listings go
# through the preparation as they would in production: the stand-in model,
# FakeWorkspace for the image host, the stand-in shop for the product the
# import created.
RSpec.describe "A successor listing" do
  include ShopifyHelpers

  let(:supplier) { create(:fnc_supplier) }
  let(:attributes) do
    {
      supplier: supplier, franchise: "Elden Ring", character: "Messmer the Impaler", studio: "Dragon Studio", scale: "1:6", edition_size: 199,
      release_date: Date.new(2027, 6, 30), release_date_precision: "day"
    }
  end
  let(:by) { "owner@example.com" }
  # The files the image host serves (product image ID => bytes), and the
  # visual fingerprints of those a spec states.
  let(:files) { {} }
  let(:prints) { {} }
  let(:automatic) { Imports::Successors::AUTOMATIC }

  attr_reader :shop

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    # The shop's editions the variants' option values are read against (#73).
    store_shop_values(editions: %w[Regular Deluxe])
    stub_openai_pipeline
  end

  def workspaces = workspaces_with(files: files, fingerprints: prints)
  def run(listing, join: true, **env) = with_env({ "IMPORT_JOIN_SUCCESSORS" => join.to_s }.merge(env)) { prepare(listing, workspaces: workspaces) }.prepared

  def serve(listing, photos)
    listing.images.order(:position).zip(photos).each { |image, bytes| files[image.id] = bytes }
    listing
  end

  def pre_order(variants: [ { full_price: BigDecimal("609.00") } ], photos: %w[front back side], **changes)
    listing = supplier_listing(**attributes, original_title: "【PRE-ORDER】Dragon Studio Messmer the Impaler 1/6 Statue", variants: variants, images: photos.size, **changes)
    serve(listing, photos)
  end

  # Its title does not name the character, and leaves no word the
  # pre-order's lacks: the title says nothing, and the photos and the model
  # decide as in #20 (#68: a title that names it carries a join of a
  # pre-order by itself, and one that leaves a word on one side makes it a
  # person's case). "The title" below gives the titles a word.
  def in_stock(variants: [ { full_price: BigDecimal("650.00") } ], photos: %w[front back side], **changes)
    listing = supplier_listing(
      **attributes, original_title: "【IN STOCK】Dragon Studio 1/6 Statue", availability: "in_stock", stock_quantity: 3,
      last_scraped_at: 10.minutes.ago, variants: variants, images: photos.size, **changes
    )
    serve(listing, photos)
  end

  # The pre-order closes: three "not found" answers, as the synchronisation records them.
  def close(listing)
    listing.update!(availability: "discontinued", delisted_at: Time.current)
    create(:product_change, product: listing, change_type: "delisted", field_name: "delisted_at", previous_value: { "availability" => "preorder" }, new_value: {})
  end

  # The product of the shop as the import created it, with its starting stock in the ledger.
  def created_in_shop(listing)
    prepared = run(listing)
    expect(prepared.state).to eq("ready")
    @shop = WritableShop.new(self)
    Shopify::ReferenceSync.call(client: shopify_client)
    Shopify::Push.new(by: by, client: shopify_client(allow_mutations: true), seal: Seal::Client.new(token: nil), write: true).call(prepared.reload)
    shop.mutations.clear
    shopify_requests.clear
    # Time passes: the push is no preview a person may be about to confirm.
    ShopPush.update_all(created_at: 1.hour.ago)
    prepared.reload
  end

  # The product of the shop as rows: a link and a paired variant of the shop per variant.
  def linked_to_shop(listing)
    prepared = run(listing)
    link = prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/#{9100 + prepared.id}", origin: "created", linked_by: by)
    prepared.variants.each do |variant|
      link.shop_variants.create!(
        prepared_variant: variant, shopify_variant_id: "gid://shopify/ProductVariant/#{9200 + variant.id}",
        inventory_item_id: "gid://shopify/InventoryItem/#{9300 + variant.id}", basis: "created", sku: variant.sku
      )
    end
    prepared.reload
  end

  # The product of the shop whose pre-order closed, as the hourly run left it.
  def closed_in_shop(**options)
    listing = pre_order(**options)
    old = linked_to_shop(listing)
    close(listing)
    run(old)
  end

  # Titles that name the studio and the character and leave the same words
  # as the pre-order's ("1:6"), in another order.
  let(:same_title) { "【IN STOCK】Messmer the Impaler Dragon Studio 1/6" }
  let(:in_stock_title) { "【IN STOCK】Dragon Studio Messmer the Impaler 1/6 Statue" }

  # The listing of a product of the shop closes after it was in stock (#68):
  # :gone (three "not found" answers), :discontinued or :out_of_stock, as the
  # synchronisation records it.
  def replace(listing, closed = :gone)
    if closed == :gone
      listing.update!(availability: "discontinued", delisted_at: Time.current)
      create(:product_change, product: listing, change_type: "delisted", field_name: "delisted_at", previous_value: { "availability" => "in_stock" }, new_value: {})
    else
      listing.update!(availability: closed.to_s)
      create(:product_change, product: listing, change_type: "availability_change", field_name: "availability", previous_value: "in_stock", new_value: closed.to_s)
    end
  end

  # The product of the shop whose listing in stock closed, as the hourly run left it.
  def replaced_in_shop(closed = :gone, **options)
    listing = in_stock(original_title: in_stock_title, **options)
    old = linked_to_shop(listing)
    replace(listing, closed)
    run(old)
  end

  def candidate = SuccessorCandidate.sole
  def due(prepared, join: true) = with_env("IMPORT_JOIN_SUCCESSORS" => join.to_s) { Imports::Pipeline.new(prepared.reload).due_step }
  def stop_codes(prepared) = prepared.steps.find_by(name: "successor").reasons("stop").map { |entry| entry["code"] }
  def later_steps(prepared) = prepared.steps.reload.where(name: %w[analysis franchise identity copy translation]).pluck(:status).uniq

  describe "a pre-order offered as in stock under a new URL" do
    it "joins the product the import created, by itself on identical photos, and the product goes on with the new listing" do
      old_listing = pre_order
      old = created_in_shop(old_listing)
      variant = ShopVariant.sole
      ledger = StockEntry.order(:id).map(&:attributes)
      surcharge, price = old.variants.sole.values_at(:price_surcharge_eur, :price_eur)
      sku = variant.sku
      close(old_listing)
      expect(run(old)).to have_attributes(state: "excluded")
      new_listing = in_stock
      openai_requests.clear

      fresh = run(new_listing, "AI_DAILY_BUDGET_USD" => "0")

      # No model: the review knew the files, and the photos carry the join.
      expect(openai_requests).to be_empty
      expect(fresh).to have_attributes(hold: "joined", state: "excluded", eligibility: "excluded")
      expect(fresh.variants.map { |row| [ row.status, row.sku ] }).to eq([ [ "withdrawn", nil ] ])
      expect(candidate).to have_attributes(status: "joined", carried_by: "identical_photos", decided_by: automatic, prepared_product: old, successor: fresh)
      expect(candidate.evidence).to include("carries" => "identical_photos", "identical" => have_attributes(size: 3))
      old.reload
      expect(old.supplier_product).to eq(new_listing)
      expect(old.variants.sole).to eq(variant.prepared_variant)
      expect(ShopVariant.sole.attributes).to eq(variant.reload.attributes)
      expect(Imports::Intake.linked(new_listing)).to eq(old)
      supply = Stock::Supply.new.for(old.active_variants).values.sole
      expect(supply).to have_attributes(kind: :can_deliver, quantity: 3)

      # The next preparation reads the new listing: in stock, a higher price, the same surcharge.
      old = run(old)
      expect(old.warehouse_location).to eq("Warehouse China")
      expect(old.variants.sole).to have_attributes(price_surcharge_eur: surcharge, supplier_price_usd: BigDecimal("650.00"))
      expect(old.variants.sole.price_eur).to be > price
      expect(old.variants.sole.sku).to eq(sku)
      expect(StockEntry.order(:id).map(&:attributes)).to eq(ledger)

      # The maintenance run refills from the same ledger once both units are sold.
      shop.sell(sku, 2)
      reader = ->(ids) { Product.where(id: ids).update_all(last_scraped_at: Time.current) }
      maintain = ->(write, confirms = nil) do
        Shopify::Push.new(by: by, client: shopify_client(allow_mutations: write), seal: Seal::Client.new(token: nil), write: write, maintain: true, supplier_reader: reader)
                     .call(old.reload, confirms: confirms)
      end
      preview = maintain.call(false)
      expect(preview.steps.map { |entry| [ entry["name"], entry["about"] ] }).to include([ "stock", { "sku" => sku, "rule" => "refill", "from" => 0, "to" => 2 } ])
      maintain.call(true, preview)
      expect(variant.reload.stock_entries.order(:id).pluck(:reason, :change)).to eq([ [ "starting_stock", 2 ], [ "refill", 2 ] ])
      expect(ShopProduct.count).to eq(1)
    end

    it "joins on photos the supplier saved again, by their visual fingerprints, and asks no model about it" do
      old = closed_in_shop
      new_listing = in_stock(photos: %w[front-again back-again side-again])
      new_listing.images.order(:position).zip(%w[front back side]).each { |image, name| prints[image.id] = saved_again(name) }
      openai_requests.clear

      fresh = run(new_listing)

      expect(asked).to eq(%w[content_review])
      expect(fresh.hold).to eq("joined")
      expect(candidate).to have_attributes(status: "joined", carried_by: "similar_photos")
      expect(candidate.evidence).to include("identical" => [], "similar" => have_attributes(size: 3))
      expect(old.reload.supplier_product).to eq(new_listing)
      # The joined product has no plan for the shop.
      expect(Shopify::ProductPlan.call(fresh.reload).blockers.map { |problem| [ problem.code, problem.detail ] })
        .to include([ "on_hold", "The listing was joined into another product of the shop, which reads it now." ])
    end

    it "keeps the same rows for a product with several variants" do
      deluxe = { full_price: BigDecimal("709.00"), options: { "Edition" => "Deluxe" } }
      regular = { full_price: BigDecimal("609.00"), options: { "Edition" => "Regular" } }
      old = closed_in_shop(variants: [ regular, deluxe ])
      shop_variants = ShopVariant.order(:id).pluck(:id, :prepared_variant_id)
      new_listing = in_stock(variants: [ regular.merge(full_price: BigDecimal("650.00")), deluxe.merge(full_price: BigDecimal("750.00")) ])

      fresh = run(new_listing)

      expect(fresh.hold).to eq("joined")
      expect(ShopVariant.order(:id).pluck(:id, :prepared_variant_id)).to eq(shop_variants)
      expect(old.reload.variants.order(:position).map { |row| [ row.edition, row.base_source.product_variant.product_id ] }).to eq([ [ "Regular", new_listing.id ], [ "Deluxe", new_listing.id ] ])
      run(old)
      expect(old.reload.variants.order(:position).map { |row| [ row.edition, row.status, row.supplier_price_usd ] }).to eq([ [ "Regular", "active", BigDecimal("650.00") ], [ "Deluxe", "active", BigDecimal("750.00") ] ])
    end
  end

  describe "orders of events, each without a second product" do
    it "joins a new listing that was prepared before the pre-order closed" do
      listing = pre_order
      old = linked_to_shop(listing)
      new_listing = in_stock
      fresh = run(new_listing)
      expect(fresh.state).to eq("review")
      expect(codes(fresh.review_reasons)).to include("possible_duplicate")
      expect(SuccessorCandidate.count).to eq(0)

      close(listing)
      run(old)
      expect(due(fresh)).to eq("successor")
      fresh = run(fresh)

      expect(fresh).to have_attributes(hold: "joined", state: "excluded")
      expect(fresh.variants.map(&:sku)).to eq([ nil ])
      expect(old.reload.supplier_product).to eq(new_listing)
    end

    it "asks the model where no photo agrees, and joins on its yes with 90 and no difference" do
      old = closed_in_shop
      stub_openai_pipeline("listing_comparison" => openai_http(openai_answer({ "same_statue" => "yes", "likelihood" => 90, "differences" => [] })))
      openai_requests.clear

      fresh = run(in_stock(photos: %w[shop-1 shop-2 shop-3]))

      expect(asked).to eq(%w[content_review listing_comparison])
      expect(openai_images(openai_requests.last).size).to eq(6)
      expect(fresh.hold).to eq("joined")
      expect(candidate).to have_attributes(status: "joined", carried_by: "model")
      expect(candidate.answer).to include("result" => "answered", "same_statue" => "yes", "likelihood" => 90, "photos" => { "old" => 3, "new" => 3 })
      expect(old.reload.decisions.sole.details).to include("automatic" => true, "carried_by" => "model", "answer" => include("likelihood" => 90))
    end

    it "leaves it to a person when the model is sure but names a difference, or says no or unsure" do
      answers = [
        { "same_statue" => "yes", "likelihood" => 97, "differences" => [ { "aspect" => "paint", "detail" => "Another colour of the cloak." } ] },
        { "same_statue" => "unsure", "likelihood" => 60, "differences" => [] },
        { "same_statue" => "no", "likelihood" => 5, "differences" => [] }
      ]
      old = closed_in_shop

      answers.each_with_index do |answer, index|
        stub_openai_pipeline("listing_comparison" => openai_http(openai_answer(answer)))
        fresh = run(in_stock(photos: [ "shop-#{index}-1", "shop-#{index}-2" ]))

        expect(fresh).to have_attributes(hold: nil, state: "review", eligibility: "manual_review")
        expect(stop_codes(fresh)).to eq(%w[successor_undecided])
        expect(later_steps(fresh)).to eq(%w[skipped])
        expect(due(fresh)).to be_nil
        expect(fresh.prepared_at).to be_nil
        # Only a decision ends the stop: ending the review accepts nothing of it.
        Imports::Decisions.new(fresh, by: "owner@example.com").finish_review
        expect(fresh.reload).to have_attributes(state: "review", prepared_at: nil)
        expect(fresh.open_review_reasons.map { |entry| entry["code"] }).to include("successor_undecided")
        fresh.update!(hold: "excluded")
      end
      expect(SuccessorCandidate.where(prepared_product: old).pluck(:status)).to eq(%w[open open open])
    end

    it "leaves it to a person when the old photos cannot be had any more" do
      gone = closed_in_shop.supplier_product.images.first
      new_listing = in_stock(photos: %w[shop-1 shop-2 shop-3])
      # The content review of the new listing fetches its own files; the comparison also the old ones, the first of them gone.
      failing = Object.new
      files = self.files
      failing.define_singleton_method(:open) do |_supplier, &block|
        block.call(FakeWorkspace.new(files: files, failures: { gone.id => Http::NotFoundError.new("HTTP 404") }))
      end

      fresh = with_env("IMPORT_JOIN_SUCCESSORS" => "true") { prepare(new_listing, workspaces: failing) }.prepared

      expect(fresh).to have_attributes(hold: nil, state: "review")
      expect(candidate.answer).to include("result" => "unavailable", "detail" => "HTTP 404")
      expect(candidate.reasons).to eq(%w[photos_do_not_carry photos_unavailable])
      expect(fresh.steps.find_by(name: "successor").reasons("stop").sole["detail"]).to include("could not be had")
    end

    it "asks nothing about a pair whose variants do not pair completely" do
      old = closed_in_shop(variants: [ { full_price: BigDecimal("609.00"), options: { "Edition" => "Regular" } }, { full_price: BigDecimal("709.00"), options: { "Edition" => "Deluxe" } } ])
      openai_requests.clear

      fresh = run(in_stock(photos: %w[shop-1 shop-2], variants: [ { full_price: BigDecimal("650.00"), options: { "Edition" => "Regular" } } ]))

      expect(asked).to eq(%w[content_review])
      expect(fresh.state).to eq("review")
      expect(candidate).to have_attributes(status: "open", prepared_product: old, answer: nil, reasons: %w[incomplete photos_do_not_carry not_compared])
    end

    it "waits where the model is needed and may not be asked, and a person can join meanwhile" do
      listing = pre_order
      old = linked_to_shop(listing)
      fresh = run(in_stock(photos: %w[shop-1 shop-2 shop-3]))
      close(listing)
      run(old)
      openai_requests.clear

      fresh = run(fresh, "AI_DAILY_BUDGET_USD" => "0")

      expect(fresh.steps.find_by(name: "successor")).to have_attributes(status: "blocked", blocked_reason: "ai_budget")
      expect(fresh).to have_attributes(state: "waiting", hold: nil)
      expect(candidate).to have_attributes(status: "open", evidence: include("carries" => nil))
      expect(openai_requests).to be_empty

      blocked = prepare(fresh, model: false, workspaces: workspaces).prepared
      expect(blocked.steps.find_by(name: "successor")).to have_attributes(status: "blocked", blocked_reason: "ai_disabled")

      Imports::Decisions.new(old, by: by).join_successor(candidate)
      expect([ fresh.reload.hold, candidate.reload.carried_by ]).to eq(%w[joined person])
    end

    it "only proposes while the switch is off, and says on what it would have joined" do
      old = closed_in_shop
      openai_requests.clear

      fresh = run(in_stock, join: false)

      expect(openai_requests).to be_empty
      expect(fresh).to have_attributes(hold: nil, state: "review")
      expect(candidate).to have_attributes(status: "open", reasons: %w[switch_off])
      expect(fresh.steps.find_by(name: "successor").reasons("stop").sole["detail"])
        .to include("prepared product #{old.id}", "3 identical", "would have been joined by itself on identical photos", "IMPORT_JOIN_SUCCESSORS is off")
      expect(due(fresh, join: false)).to be_nil

      # Switched on, the next run joins.
      expect(due(fresh)).to eq("successor")
      expect(run(fresh).hold).to eq("joined")
    end

    it "prepares the new listing on after a person refused, and the old guards apply" do
      old = closed_in_shop
      fresh = run(in_stock(photos: %w[shop-1 shop-2]), join: false)
      expect(fresh.state).to eq("review")

      Imports::Decisions.new(old, by: by).refuse_successor(candidate)
      fresh = run(fresh)

      expect(fresh.steps.find_by(name: "successor")).to have_attributes(status: "succeeded", result: include("details" => { "candidates" => 0 }))
      expect(later_steps(fresh)).to eq(%w[succeeded])
      expect(fresh.state).to eq("review")
      expect(codes(fresh.review_reasons)).to include("possible_duplicate")
      expect(fresh.hold).to be_nil
    end

    it "joins nothing by itself when two new listings may succeed the product" do
      closed_in_shop
      # Its variants are read; its content review waits for model work.
      second = prepare(in_stock, model: false, workspaces: workspaces).prepared

      first = run(in_stock)

      expect([ first.hold, second.reload.hold ]).to eq([ nil, nil ])
      expect(SuccessorCandidate.where(successor: first).sole).to have_attributes(status: "open", reasons: %w[several_successors])
      expect(stop_codes(first)).to eq(%w[successor_undecided])
      expect(first.state).to eq("review")
    end

    it "waits while a person is at the product of the shop, or another process works on it" do
      old = closed_in_shop
      old.update!(run_requested_at: Time.current)

      fresh = run(in_stock)

      expect(fresh.steps.find_by(name: "successor")).to have_attributes(status: "blocked", blocked_reason: "successor_busy")
      expect([ fresh.hold, fresh.state, candidate.status ]).to eq([ nil, "waiting", "open" ])
      expect(due(fresh)).to eq("successor")

      old.update!(run_requested_at: nil)
      config = ActiveRecord::Base.connection_db_config.configuration_hash
      other = PG.connect({ dbname: config[:database], host: config[:host], port: config[:port], user: config[:username], password: config[:password] }.compact)
      other.exec("SELECT pg_advisory_lock(#{Imports::Lock::NAMESPACE}, #{old.id})")
      expect(run(fresh).steps.find_by(name: "successor")).to have_attributes(status: "blocked", blocked_reason: "successor_busy")
      other.close

      expect(run(fresh).hold).to eq("joined")
    ensure
      other&.close unless other&.finished?
    end

    it "never joins on a provider error" do
      closed_in_shop
      stub_openai_pipeline("listing_comparison" => openai_http(openai_error(message: "The server had an error."), status: 500))

      fresh = run(in_stock(photos: %w[shop-1 shop-2 shop-3]))

      expect(fresh.steps.find_by(name: "successor")).to have_attributes(status: "failed")
      expect([ fresh.hold, candidate.status, candidate.answer ]).to eq([ nil, "open", nil ])
      expect(fresh.state).to eq("failed")
    end
  end

  # #68 (owner, 2026-12-13): "first compare the title, and where there is
  # doubt, the photos in a second step; mostly the title will be enough".
  describe "the title" do
    it "joins a pre-order by itself on the same title, with no photo in common and no question to the model" do
      old = closed_in_shop
      openai_requests.clear

      fresh = run(in_stock(original_title: same_title, photos: %w[shop-1 shop-2 shop-3]))

      expect(asked).to eq(%w[content_review])
      expect(fresh.hold).to eq("joined")
      expect(candidate).to have_attributes(status: "joined", carried_by: "same_title", decided_by: automatic, answer: nil)
      expect(candidate.evidence).to include("identical" => [], "similar" => [], "title" => include("carries" => true, "left" => { "old" => [ "1:6" ], "new" => [ "1:6" ] }))
      expect(old.reload.decisions.sole.details).to include("automatic" => true, "carried_by" => "same_title")
      expect(old.supplier_product).to eq(candidate.product)
    end

    it "only proposes while the switch is off, and says it would have joined on the same title" do
      old = closed_in_shop

      fresh = run(in_stock(original_title: same_title, photos: %w[shop-1 shop-2]), join: false)

      expect(candidate).to have_attributes(status: "open", reasons: %w[switch_off])
      expect(fresh.steps.find_by(name: "successor").reasons("stop").sole["detail"]).to include(
        "prepared product #{old.id}", "whose pre-order listing #{old.supplier_product.id} closed.",
        "Titles: the same apart from the listing's state, the studio and the character.", "would have been joined by itself on the same title"
      )
    end

    it "joins nothing on a title that carries where the variants do not pair completely, and asks nothing" do
      closed_in_shop(variants: [ { full_price: BigDecimal("609.00"), options: { "Edition" => "Regular" } }, { full_price: BigDecimal("709.00"), options: { "Edition" => "Deluxe" } } ])
      openai_requests.clear

      fresh = run(in_stock(original_title: same_title, photos: %w[shop-1 shop-2], variants: [ { full_price: BigDecimal("650.00"), options: { "Edition" => "Regular" } } ]))

      expect(asked).to eq(%w[content_review])
      expect(fresh).to have_attributes(hold: nil, state: "review")
      expect(candidate).to have_attributes(status: "open", answer: nil, reasons: %w[incomplete])
    end

    it "lets a model's no from an earlier run keep the title from carrying" do
      closed_in_shop
      stub_openai_pipeline("listing_comparison" => openai_http(openai_answer({ "same_statue" => "no", "likelihood" => 5, "differences" => [] })))
      fresh = run(in_stock(photos: %w[shop-1 shop-2 shop-3]))
      expect(candidate).to have_attributes(status: "open", answer: include("same_statue" => "no", "prompt_version" => "1"))
      # A pre-order is asked in the wording of #20.
      expect(openai_requests.last["instructions"]).to eq(Ai::Prompts::ListingComparison::INSTRUCTIONS)
      expect(openai_text(openai_requests.last)).to include("The first listing, which took pre-orders.")
      openai_requests.clear

      fresh.supplier_product.update!(original_title: same_title)
      fresh = run(fresh)

      expect(openai_requests.map { |body| openai_schema(body) }).not_to include("listing_comparison")
      expect(fresh.hold).to be_nil
      expect(candidate.reload).to have_attributes(status: "open", answer: include("same_statue" => "no"), evidence: include("title" => include("carries" => true)))
      expect(candidate.reasons).to eq(%w[photos_do_not_carry comparison_doubts])
    end

    it "leaves a pair whose titles leave a word on one side to a person, whatever the photos say" do
      old = closed_in_shop
      openai_requests.clear

      fresh = run(in_stock(original_title: "#{in_stock_title} with LED"))

      expect(asked).to eq([])
      expect(fresh).to have_attributes(hold: nil, state: "review")
      expect(candidate).to have_attributes(status: "open", reasons: %w[title_differs], evidence: include("carries" => "identical_photos", "title" => include("carries" => false)))
      expect(fresh.steps.find_by(name: "successor").reasons("stop").sole["detail"]).to include(
        "prepared product #{old.id}", "Titles: they differ (the new listing also says led).", "Photos: 3 identical", "one title says a word the other lacks"
      )
    end
  end

  # #68 (owner, 2026-12-13, decision 5 of #51): a listing in stock that the
  # supplier takes down and offers again under a new URL.
  describe "an in-stock listing the supplier replaces with a new one" do
    it "joins by itself on the same title and an agreeing photo, and the product goes on with the new listing" do
      old_listing = in_stock(original_title: in_stock_title)
      old = created_in_shop(old_listing)
      variant = ShopVariant.sole
      sku = variant.sku
      ledger = StockEntry.order(:id).map(&:attributes)
      replace(old_listing)
      expect(run(old).state).to eq("excluded")
      new_listing = in_stock(original_title: same_title, photos: %w[front shop-2 shop-3])
      openai_requests.clear

      fresh = run(new_listing)

      expect(asked).to eq(%w[content_review])
      expect(fresh.hold).to eq("joined")
      expect(candidate).to have_attributes(status: "joined", carried_by: "same_title", decided_by: automatic)
      expect(candidate.basis["former_listing"]).to include("id" => old_listing.id, "delisted" => true, "known_as" => "gone", "pre_order" => nil)
      expect(candidate.evidence["identical"].size).to eq(1)
      old.reload
      expect(old.supplier_product).to eq(new_listing)
      expect(ShopVariant.sole.attributes).to eq(variant.reload.attributes)
      old = run(old)
      expect(old.variants.sole.sku).to eq(sku)
      expect(StockEntry.order(:id).map(&:attributes)).to eq(ledger)
      expect(ShopProduct.count).to eq(1)
    end

    it "leaves it to a person where the titles leave a word on one side, also with identical photos" do
      replaced_in_shop

      fresh = run(in_stock(original_title: "#{in_stock_title} Deluxe"))

      expect(fresh).to have_attributes(hold: nil, state: "review")
      expect(candidate).to have_attributes(status: "open", reasons: %w[title_differs], evidence: include("carries" => "identical_photos"))
    end

    it "leaves it to a person where the title carries and no photo agrees, and asks no model" do
      old = replaced_in_shop
      openai_requests.clear

      fresh = run(in_stock(original_title: same_title, photos: %w[shop-1 shop-2 shop-3]))

      expect(asked).to eq(%w[content_review])
      expect(fresh).to have_attributes(hold: nil, state: "review")
      expect(candidate).to have_attributes(status: "open", answer: nil, reasons: %w[photos_do_not_carry not_compared title_and_photo_needed])
      expect(fresh.steps.find_by(name: "successor").reasons("stop").sole["detail"]).to include(
        "whose listing #{old.supplier_product.id} is gone.", "Titles: the same apart from", "needs the same title and at least one identical or similar photo"
      )
    end

    it "makes no candidate of a listing that is only sold out: the new listing goes on as before" do
      replaced_in_shop(:out_of_stock)

      fresh = run(in_stock(original_title: same_title))

      expect(SuccessorCandidate.count).to eq(0)
      expect(fresh.steps.find_by(name: "successor")).to have_attributes(status: "succeeded", result: include("details" => { "candidates" => 0 }))
      expect(codes(fresh.review_reasons)).to include("possible_duplicate")
    end

    it "proposes for a listing shown as discontinued and not gone" do
      old = replaced_in_shop(:discontinued)

      fresh = run(in_stock(original_title: same_title, photos: %w[front shop-2]), join: false)

      expect(old.supplier_product).not_to be_delisted
      expect(candidate).to have_attributes(status: "open", reasons: %w[switch_off])
      expect(candidate.basis["former_listing"]).to include("known_as" => "discontinued", "delisted" => false)
      expect(fresh.steps.find_by(name: "successor").reasons("stop").sole["detail"]).to include("whose listing #{old.supplier_product.id} is shown as discontinued.")
    end

    it "asks the model in the second wording where neither the title nor a photo agrees, and never joins on its answer" do
      replaced_in_shop
      stub_openai_pipeline("listing_comparison" => openai_http(openai_answer({ "same_statue" => "yes", "likelihood" => 100, "differences" => [] })))
      openai_requests.clear

      fresh = run(in_stock(photos: %w[shop-1 shop-2 shop-3]))

      expect(asked).to eq(%w[content_review listing_comparison])
      body = openai_requests.last
      expect(body["instructions"]).to eq(Ai::Prompts::ListingComparison::REPLACED_INSTRUCTIONS)
      expect(openai_text(body)).to include("The first listing, which is closed or gone.")
      expect(openai_text(body)).not_to match(/pre-?order/i)
      expect(fresh.hold).to be_nil
      expect(candidate).to have_attributes(status: "open", answer: include("prompt_version" => "replaced-1", "same_statue" => "yes", "likelihood" => 100))
      expect(candidate.reasons).to eq(%w[title_and_photo_needed])
    end

    it "prepares the new listing on after a person said it is another statue, and does not propose it again" do
      old = replaced_in_shop
      fresh = run(in_stock(original_title: same_title, photos: %w[shop-1 shop-2]))
      expect(candidate.status).to eq("open")

      Imports::Decisions.new(old, by: by).refuse_successor(candidate)
      fresh = run(fresh)

      expect(Imports::Successors::Rule.predecessors(fresh)).to be_empty
      expect(later_steps(fresh)).to eq(%w[succeeded])
      expect(codes(fresh.review_reasons)).to include("possible_duplicate")
      expect(SuccessorCandidate.sole.status).to eq("refused")
    end

    it "lets the proposal lapse once the old listing comes back, and prepares the new listing on" do
      old = replaced_in_shop
      fresh = run(in_stock(original_title: same_title, photos: %w[shop-1 shop-2]))
      expect(candidate.status).to eq("open")

      old.supplier_product.update!(availability: "in_stock", delisted_at: nil)
      expect(due(fresh)).to eq("successor")
      fresh = run(fresh)

      expect(candidate.reload.status).to eq("lapsed")
      expect(later_steps(fresh)).to eq(%w[succeeded])
    end

    it "takes up a new listing prepared before the old one was gone once it is gone, and not before" do
      listing = in_stock(original_title: in_stock_title)
      old = linked_to_shop(listing)
      fresh = run(in_stock(original_title: same_title, photos: %w[front shop-2]))
      expect(codes(fresh.review_reasons)).to include("possible_duplicate")
      expect(due(fresh)).to be_nil

      replace(listing)
      run(old)
      expect(due(fresh)).to eq("successor")
      expect(run(fresh).hold).to eq("joined")
    end

    it "names in the step's input nothing it did not name before (#68): neither how the old listing is known nor the titles" do
      replaced_in_shop
      fresh = run(in_stock(original_title: same_title, photos: %w[shop-1 shop-2]), join: false)
      prepared = PreparedProduct.find(fresh.id)
      context = Imports::Context.new(prepared: prepared, product: prepared.supplier_product, client: nil, workspace: nil, ai_blocker: nil, now: Time.current, random: nil, directory: nil)

      input = Imports::Steps::CompareSuccessor.new(context).input

      expect(input.keys).to eq(%w[listing in_shop variants photos candidates refused join])
      expect(input["candidates"].sole.keys).to eq(%w[product variants photos evidence listing successors])
      expect(input["candidates"].sole["evidence"].keys).to eq(%w[version photos fingerprinted identical similar shared shared_similar carries])
    end
  end

  # #71 (owner, 2026-12-14): a pause or an exclusion of either listing ends a
  # proposal; after a release it comes back at the next run of the step
  # where the rule still names the pair; no time limit.
  describe "a lapse" do
    def decide(prepared) = Imports::Decisions.new(prepared, by: by)
    def logged(action) = ImportDecision.where(action: action).order(:id).map { |entry| [ entry.prepared_product_id, entry.decided_by, entry.details ] }

    it "ends the proposal when a person pauses the new listing, and the next run after the release opens the same row again" do
      old = closed_in_shop
      fresh = run(in_stock, join: false)
      row = candidate

      decide(fresh).pause
      expect(row.reload).to have_attributes(status: "lapsed", lapse_reason: "listing_paused")
      expect(due(fresh)).to be_nil

      decide(fresh).release
      expect(row.reload.status).to eq("lapsed")
      expect(due(fresh, join: false)).to eq("successor")
      fresh = run(fresh, join: false)

      expect(SuccessorCandidate.sole).to have_attributes(id: row.id, status: "open", lapse_reason: nil, lapsed_at: nil, reasons: %w[switch_off])
      expect(stop_codes(fresh)).to eq(%w[successor_undecided])
      expect(fresh.steps.find_by(name: "successor").details).to include("reopened" => [ row.id ])
      shared = { "candidate" => row.id, "listing" => fresh.supplier_product.id, "former_listing" => old.supplier_product.id, "lapsed_for" => "listing_paused" }
      expect(logged("reopen_successor")).to eq([ [ old.id, automatic, shared.merge("successor" => fresh.id) ], [ fresh.id, automatic, shared.merge("product" => old.id) ] ])
      expect(due(fresh, join: false)).to be_nil
    end

    it "stays lapsed after the release where the old listing is offered again meanwhile, and the new listing is prepared on" do
      old = closed_in_shop
      fresh = run(in_stock, join: false)
      decide(fresh).pause
      old.supplier_product.update!(availability: "in_stock", delisted_at: nil)

      decide(fresh).release
      fresh = run(fresh)

      expect(candidate).to have_attributes(status: "lapsed", lapse_reason: "listing_paused")
      expect(later_steps(fresh)).to eq(%w[succeeded])
      expect(ImportDecision.where(action: "reopen_successor")).to be_empty
    end

    it "makes the new listing's step due after a pause and a release of the product of the shop, also without a run between" do
      old = closed_in_shop
      fresh = run(in_stock, join: false)

      decide(old).pause
      expect(candidate).to have_attributes(status: "lapsed", lapse_reason: "product_paused")
      decide(old).release

      expect(due(fresh, join: false)).to eq("successor")
      expect(run(fresh, join: false)).to have_attributes(state: "review")
      expect(candidate.reload).to have_attributes(status: "open", lapse_reason: nil)
    end

    it "ends the proposal when the new listing is gone, at its next run, and the next run after it is listed again opens it again" do
      old = closed_in_shop
      fresh = run(in_stock, join: false)
      fresh.supplier_product.update!(availability: "discontinued", delisted_at: Time.current)

      fresh = run(fresh, join: false)

      expect(fresh).to have_attributes(state: "excluded")
      expect(codes(fresh.exclusion_reasons)).to eq(%w[supplier_delisted])
      expect(candidate).to have_attributes(status: "lapsed", lapse_reason: "listing_gone")
      expect(logged("lapse_successor").map { |id, who, details| [ id, who, details["reason"], details["cause"] ] })
        .to eq([ [ old.id, automatic, "listing_gone", "preparation" ], [ fresh.id, automatic, "listing_gone", "preparation" ] ])

      fresh.supplier_product.update!(availability: "in_stock", delisted_at: nil)
      run(fresh, join: false)

      expect(candidate.reload).to have_attributes(status: "open", lapse_reason: nil)
    end

    it "ends the proposal when the content review excludes the new listing, with the exclusion's code" do
      closed_in_shop
      fresh = run(in_stock, join: false)
      # The supplier adds a photo to the gallery, and the content review excludes the product for it.
      files[create(:product_image, product: fresh.supplier_product, position: 3).id] = "explicit"
      stub_openai_pipeline("content_review" => openai_review(1 => [ "excluded", "explicit_sexual_act" ]))

      fresh = run(fresh, join: false)

      expect(codes(fresh.exclusion_reasons)).to eq(%w[explicit_content])
      expect(candidate).to have_attributes(status: "lapsed", lapse_reason: "listing_ruled_out")
      expect(fresh.decisions.find_by(action: "lapse_successor").details).to include("reason" => "listing_ruled_out", "exclusions" => %w[explicit_content])
    end

    it "lapses for no_longer_candidate once the old listing comes back, and the step is not due again afterwards" do
      old = replaced_in_shop
      fresh = run(in_stock(original_title: same_title, photos: %w[shop-1 shop-2]))

      old.supplier_product.update!(availability: "in_stock", delisted_at: nil)
      fresh = run(fresh)

      expect(candidate).to have_attributes(status: "lapsed", lapse_reason: "no_longer_candidate")
      expect(fresh.steps.find_by(name: "successor").details).to include("candidates" => 0, "lapsed" => [ candidate.id ])
      expect(fresh.decisions.find_by(action: "lapse_successor").details).to include("cause" => "step")
      expect(due(fresh)).to be_nil
    end

    it "leaves the step's input as it was: before a lapse, after it and after the reopening" do
      closed_in_shop
      fresh = run(in_stock, join: false)
      bystander = run(in_stock(character: "Rellana", photos: %w[rellana-1]), join: false)
      digest = lambda do |prepared|
        prepared = PreparedProduct.find(prepared.id)
        context = Imports::Context.new(prepared: prepared, product: prepared.supplier_product, client: nil, workspace: nil, ai_blocker: nil, now: Time.current, random: nil, directory: nil)
        step = Imports::Steps::CompareSuccessor.new(context)
        [ step.input, step.fingerprint ]
      end
      before = digest.call(fresh)
      expect(digest.call(bystander).first).to eq(Imports::Steps::CompareSuccessor::NONE)

      Imports::Successors::Lapse.call(SuccessorCandidate.all, by: by, cause: "spec", reason: "listing_paused", rearm: false)
      expect(digest.call(fresh)).to eq(before)
      expect([ due(fresh, join: false), due(bystander, join: false) ]).to eq([ nil, nil ])

      fresh.steps.find_by(name: "successor").update!(input_fingerprint: nil)
      run(fresh, join: false)

      expect(candidate.reload.status).to eq("open")
      expect(digest.call(fresh)).to eq(before)
      expect(due(bystander, join: false)).to be_nil
    end
  end

  describe "the scheduled run" do
    it "takes up neither a stopped nor a joined product, and makes a dry run of neither" do
      released = {
        "IMPORT_AUTOMATION" => "dry_run", "IMPORT_AI_ENABLED" => "true", "OPENAI_API_KEY" => AiHelpers::TEST_API_KEY,
        "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN
      }
      old = closed_in_shop
      joined = run(in_stock)
      closed_in_shop(character: "Rellana", photos: %w[rellana-1 rellana-2])
      stopped = run(in_stock(character: "Rellana", photos: %w[rellana-1 rellana-2]), join: false)
      expect([ joined.state, stopped.state ]).to eq(%w[excluded review])
      @shop = WritableShop.new(self)
      Shopify::ReferenceSync.call(client: shopify_client)

      selection = with_env(released) { Imports::Automation::Selection.new(since: nil, limit: 10).call }
      expect(selection.prepared).to eq([ old ])

      import_run = with_env(released) { Imports::Automation::Run.new(workspaces: workspaces).call.run }

      expect(import_run.status).not_to eq("failed")
      dry_runs = ShopPush.where(started_by: Imports::Automation::BY).pluck(:prepared_product_id)
      expect(dry_runs).not_to include(joined.id, stopped.id)
      expect([ joined.reload.hold, stopped.reload.state ]).to eq([ "joined", "review" ])
    end
  end

  # Part 1 of #51 (owner, 2026-12-11, confirmed 2026-12-13): a listing that
  # closed or is gone gives the owner's own units, otherwise 0, and nothing
  # is lowered while a successor is proposed. No code of #20 changes; these
  # are the cases of the plan's section 6.
  describe "the stock of the product of the shop" do
    let(:reader) { ->(ids) { Product.where(id: ids).update_all(last_scraped_at: Time.current) } }

    def maintain(prepared, write: false, confirms: nil)
      Shopify::Push.new(by: by, client: shopify_client(allow_mutations: write), seal: Seal::Client.new(token: nil), write: write, maintain: true, supplier_reader: reader)
                   .call(prepared.reload, confirms: confirms)
    end

    # A dry run of keeping the stock, and the write that confirms it.
    def maintained(prepared)
      preview = maintain(prepared)
      [ preview, maintain(prepared, write: true, confirms: preview) ]
    end

    def stock_steps(push) = push.steps.select { |entry| entry["name"] == "stock" }.map { |entry| entry["about"] }
    def ledger(variant) = variant.stock_entries.reload.order(:id).pluck(:reason, :change)

    # The variants of the shop as rows the import keeps the stock of, two on offer each.
    def keep_stock(prepared)
      prepared.shop_product.shop_variants.map do |variant|
        variant.update!(location_id: StockHelpers::STOCK_LOCATION, managed_since: 1.day.ago, managed_by: by, purchases_count_from: 1.day.ago.to_date)
        started_with(variant)
        shop_stated(variant, 2)
      end
    end

    it "stays while a successor is proposed, the own units all the same, and goes to 0 once the proposal is refused" do
      old_listing = pre_order
      old = created_in_shop(old_listing)
      variant = ShopVariant.sole
      sku = variant.sku
      close(old_listing)
      old = run(old)
      expect(old.state).to eq("excluded")
      run(in_stock, join: false)
      expect(candidate.status).to eq("open")

      preview = maintain(old)
      expect(stock_steps(preview)).to eq([])
      expect(preview.problems.detect { |problem| problem["code"] == "successor_proposed" }["detail"]).to include(sku, "The listing is gone", "A successor listing is proposed")

      # The owner's own units come first, whatever is proposed.
      Imports::Decisions.new(old, by: by).record_purchase(variant, quantity: 3, purchased_on: Date.current, reference: "PO-1")
      expect(stock_steps(maintain(old))).to eq([ { "sku" => sku, "rule" => "own_goods", "from" => 2, "to" => 3 } ])
      variant.purchases.sole.update_columns(voided_at: Time.current, voided_by: by)

      Imports::Decisions.new(old, by: by).refuse_successor(candidate)
      preview, push = maintained(old)

      expect(stock_steps(preview)).to eq([ { "sku" => sku, "rule" => "listing_closed", "from" => 2, "to" => 0 } ])
      expect(push.status).to eq("done")
      expect(shop.stock_of(sku)).to eq(0)
      expect(ledger(variant)).to eq([ [ "starting_stock", 2 ], [ "listing_closed", -2 ] ])
    end

    it "goes to 0 at a closed pre-order, and the 0 does not linger once the successor is joined: the refill goes on from the same ledger" do
      old_listing = pre_order
      old = created_in_shop(old_listing)
      variant = ShopVariant.sole
      sku = variant.sku
      shop.sell(sku, 1)
      close(old_listing)
      old = run(old)

      _, push = maintained(old)
      expect(push.status).to eq("done")
      expect(ledger(variant)).to eq([ [ "starting_stock", 2 ], [ "listing_closed", -1 ] ])
      expect(shop.stock_of(sku)).to eq(0)
      # Time passes: the run is no preview a person may be about to confirm.
      ShopPush.update_all(created_at: 1.hour.ago)

      fresh = run(in_stock)
      expect(fresh.hold).to eq("joined")
      old = run(old)
      expect(Stock::Supply.new.of(old.variants.sole)).to have_attributes(kind: :can_deliver, successor_proposed: false)

      preview, push = maintained(old)

      expect(stock_steps(preview)).to eq([ { "sku" => sku, "rule" => "refill", "from" => 0, "to" => 2 } ])
      expect(push.status).to eq("done")
      # 2 offered and 1 sold; minus 1 to 0; plus 2.
      expect(ledger(variant)).to eq([ [ "starting_stock", 2 ], [ "listing_closed", -1 ], [ "refill", 2 ] ])
      expect(shop.stock_of(sku)).to eq(2)
    end

    # #68 (owner, 2026-12-13: "if a photo matches, it is the same figure").
    it "stays for a replaced listing whose proposal has an agreeing photo, the own units all the same, and goes to 0 once it is refused" do
      old_listing = in_stock(original_title: in_stock_title)
      old = created_in_shop(old_listing)
      variant = ShopVariant.sole
      sku = variant.sku
      replace(old_listing)
      old = run(old)
      run(in_stock(original_title: "#{in_stock_title} Deluxe", photos: %w[front shop-2]), join: false)
      expect(candidate).to have_attributes(status: "open", reasons: %w[title_differs])

      preview = maintain(old)
      expect(stock_steps(preview)).to eq([])
      expect(preview.problems.detect { |problem| problem["code"] == "successor_proposed" }["detail"]).to include(sku, "The listing is gone", "A successor listing is proposed")

      Imports::Decisions.new(old, by: by).record_purchase(variant, quantity: 3, purchased_on: Date.current, reference: "PO-3")
      expect(stock_steps(maintain(old))).to eq([ { "sku" => sku, "rule" => "own_goods", "from" => 2, "to" => 3 } ])
      variant.purchases.sole.update_columns(voided_at: Time.current, voided_by: by)

      Imports::Decisions.new(old, by: by).refuse_successor(candidate)
      expect(stock_steps(maintain(old))).to eq([ { "sku" => sku, "rule" => "listing_closed", "from" => 2, "to" => 0 } ])
    end

    it "goes to 0 for a replaced listing whose proposal has the same title and no photo in common, and the refill follows once a person joins" do
      old_listing = in_stock(original_title: in_stock_title)
      old = created_in_shop(old_listing)
      variant = ShopVariant.sole
      sku = variant.sku
      replace(old_listing)
      old = run(old)
      run(in_stock(original_title: same_title, photos: %w[shop-1 shop-2]))
      expect(candidate).to have_attributes(status: "open", reasons: %w[photos_do_not_carry not_compared title_and_photo_needed])
      expect(Stock::Supply.new.of(old.variants.sole)).to have_attributes(kind: :closed, successor_proposed: false, detail: include("no photo of the two agrees"))

      preview, push = maintained(old)
      expect(stock_steps(preview)).to eq([ { "sku" => sku, "rule" => "listing_closed", "from" => 2, "to" => 0 } ])
      expect(push.status).to eq("done")
      expect(ledger(variant)).to eq([ [ "starting_stock", 2 ], [ "listing_closed", -2 ] ])
      ShopPush.update_all(created_at: 1.hour.ago)

      Imports::Decisions.new(old, by: by).join_successor(candidate)
      old = run(old)
      expect(Stock::Supply.new.of(old.variants.sole)).to have_attributes(kind: :can_deliver, successor_proposed: false)
      preview, push = maintained(old)

      expect(stock_steps(preview)).to eq([ { "sku" => sku, "rule" => "refill", "from" => 0, "to" => 2 } ])
      expect(push.status).to eq("done")
      expect(ledger(variant)).to eq([ [ "starting_stock", 2 ], [ "listing_closed", -2 ], [ "refill", 2 ] ])
    end

    it "stays for a closed pre-order whose proposal has no photo in common, as before #68" do
      old_listing = pre_order
      old = created_in_shop(old_listing)
      close(old_listing)
      old = run(old)
      run(in_stock(photos: %w[shop-1 shop-2]), join: false)
      expect(candidate.evidence).to include("identical" => [], "similar" => [])

      expect(stock_steps(maintain(old))).to eq([])
      expect(Stock::Supply.new.of(old.variants.sole)).to have_attributes(kind: :closed, successor_proposed: true)
    end

    it "gives a variant without a pair after a join its closed listing: the own units, otherwise 0" do
      regular = { full_price: BigDecimal("609.00"), options: { "Edition" => "Regular" } }
      deluxe = { full_price: BigDecimal("709.00"), options: { "Edition" => "Deluxe" } }
      old = closed_in_shop(variants: [ regular, deluxe ])
      run(in_stock(photos: %w[shop-1 shop-2], variants: [ regular.merge(full_price: BigDecimal("650.00")) ]), join: false)
      shop_variants = keep_stock(old)
      Imports::Decisions.new(old, by: by).join_successor(candidate)

      by_edition = old.reload.variants.index_by(&:edition)
      supply = Stock::Supply.new.for(by_edition.values)
      expect(supply.fetch(by_edition["Regular"].id)).to have_attributes(kind: :can_deliver, successor_proposed: false)
      expect(supply.fetch(by_edition["Deluxe"].id)).to have_attributes(kind: :closed, successor_proposed: false)
      paired, unpaired = shop_variants.partition { |variant| variant.prepared_variant_id == by_edition["Regular"].id }
      expect(paired.sole.decision(supply.fetch(by_edition["Regular"].id))).to have_attributes(reason: "on_offer")
      expect(unpaired.sole.decision(supply.fetch(by_edition["Deluxe"].id))).to have_attributes(target: 0, reason: "listing_closed")

      Imports::Decisions.new(old, by: by).record_purchase(unpaired.sole, quantity: 1, purchased_on: Date.current, reference: "PO-2")
      expect(unpaired.sole.reload.decision(supply.fetch(by_edition["Deluxe"].id))).to have_attributes(target: 1, reason: "own_goods")
    end

    it "goes back to the closed listing after an undo: what a run wrote stays in the ledger, and the stock is due for 0" do
      old_listing = pre_order
      old = created_in_shop(old_listing)
      variant = ShopVariant.sole
      sku = variant.sku
      close(old_listing)
      old = run(old)
      run(in_stock, join: false)
      Imports::Decisions.new(old, by: by).join_successor(candidate)
      old = run(old)
      shop.sell(sku, 2)
      _, push = maintained(old)
      expect(push.status).to eq("done")
      expect(ledger(variant)).to eq([ [ "starting_stock", 2 ], [ "refill", 2 ] ])

      Imports::Decisions.new(old, by: by).undo_join(candidate)

      expect(candidate.reload.status).to eq("refused")
      row = Stock::Status.rows(ShopVariant.where(id: variant.id)).sole
      expect(row.supplier).to have_attributes(kind: :closed, successor_proposed: false)
      expect(row.decision).to have_attributes(target: 0, reason: "listing_closed")
      expect(row).to be_due
      expect(ledger(variant)).to eq([ [ "starting_stock", 2 ], [ "refill", 2 ] ])
    end

    # #71 (owner, 2026-12-14): the hold ends with the lapse; what a run
    # lowered meanwhile stays lowered, and a proposal that opens again holds again.
    it "goes to 0 once the new listing is paused, and stays again once the proposal opens again after the release" do
      old_listing = pre_order
      old = created_in_shop(old_listing)
      variant = ShopVariant.sole
      sku = variant.sku
      close(old_listing)
      old = run(old)
      fresh = run(in_stock, join: false)
      expect(stock_steps(maintain(old))).to eq([])

      Imports::Decisions.new(fresh, by: by).pause

      expect(Stock::Supply.new.of(old.variants.sole)).to have_attributes(kind: :closed, successor_proposed: false)
      preview, push = maintained(old)
      expect(stock_steps(preview)).to eq([ { "sku" => sku, "rule" => "listing_closed", "from" => 2, "to" => 0 } ])
      expect(push.status).to eq("done")
      ShopPush.update_all(created_at: 1.hour.ago)

      Imports::Decisions.new(fresh, by: by).release
      run(fresh, join: false)

      expect(candidate).to have_attributes(status: "open")
      expect(Stock::Supply.new.of(old.reload.variants.sole)).to have_attributes(kind: :closed, successor_proposed: true)
      expect(stock_steps(maintain(old))).to eq([])
      expect(ledger(variant)).to eq([ [ "starting_stock", 2 ], [ "listing_closed", -2 ] ])
      expect(shop.stock_of(sku)).to eq(0)
    end

    it "offers the own units once the new listing is excluded, and a preview a person made before the lapse no longer carries a write" do
      old_listing = pre_order
      old = created_in_shop(old_listing)
      variant = ShopVariant.sole
      sku = variant.sku
      close(old_listing)
      old = run(old)
      fresh = run(in_stock, join: false)
      Imports::Decisions.new(old, by: by).record_purchase(variant, quantity: 3, purchased_on: Date.current, reference: "PO-71")
      preview = maintain(old)
      expect(stock_steps(preview)).to eq([ { "sku" => sku, "rule" => "own_goods", "from" => 2, "to" => 3 } ])
      expect(Shopify::Preview.refusal(preview, old.reload)).to be_nil

      Imports::Decisions.new(fresh, by: by).exclude

      expect(Shopify::Preview.refusal(preview, old.reload)).to eq("Somebody changed something on this page after the dry run. Make the dry run again.")
      variant.purchases.sole.update_columns(voided_at: Time.current, voided_by: by)
      expect(stock_steps(maintain(old))).to eq([ { "sku" => sku, "rule" => "listing_closed", "from" => 2, "to" => 0 } ])
    end
  end

  describe "an undo" do
    # What a join changes and an undo puts back.
    def snapshot(*products)
      products.map do |product|
        product.reload
        [
          product.hold, product.sources.map { |source| [ source.product_id, source.role ] },
          product.variants.order(:id).map { |row| [ row.id, row.variant_key, row.status, row.base_source&.product_variant_id ] }
        ]
      end
    end

    it "puts both products back as they were after the product was prepared again, and the pair is not proposed again" do
      old = closed_in_shop
      variant = ShopVariant.sole
      started = variant.stock_entries.create!(reason: "starting_stock", quantity_before: 0, quantity_after: 2, change: 2, location_id: "gid://shopify/Location/11",
                                              recorded_by: by, created_at: 1.day.ago)
      fresh = run(in_stock, join: false)
      before = snapshot(old, fresh)
      Imports::Decisions.new(old, by: by).join_successor(candidate)
      expect(run(old).supplier_product).to eq(candidate.product)

      Imports::Decisions.new(old, by: by).undo_join(candidate)

      expect(snapshot(old, fresh)).to eq(before)
      expect(variant.stock_entries.reload).to eq([ started ])
      expect(candidate.reload.status).to eq("refused")
      expect(Imports::Successors::Rule.predecessors(fresh)).to be_empty
      expect(due(fresh)).to eq("successor")
      expect(run(fresh)).to have_attributes(hold: nil, eligibility: "manual_review")
      expect(fresh.variants.map(&:sku)).to all(be_present)
      expect(SuccessorCandidate.count).to eq(1)
    end
  end
end
