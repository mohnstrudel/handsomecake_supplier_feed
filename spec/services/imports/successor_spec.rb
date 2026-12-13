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
