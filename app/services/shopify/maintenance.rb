module Shopify
  # The maintenance run of a product the shop has: Shopify::Push with
  # `maintain: true` (docs/SHOPIFY.md, "Stock"). It creates and completes
  # nothing. What it may send:
  #
  # * the stock of each variant the import manages, where the stock rule
  #   (Stock::Policy) wants another number than the shop has. It is written
  #   as a compare-and-set against the number just read: a sale in between
  #   makes the write fail instead of being overwritten. Each write the shop
  #   accepted is entered in the ledger (stock_entries) at once;
  # * for a product the import created, and only while nothing blocks its
  #   plan: the plan's price where it is higher than the shop's (never a
  #   lower one), the cost where it differs, and the warehouse location
  #   where the plan says another;
  # * "Released in China" (owner, 2026-12-29, #168): the warehouse location
  #   of a product the import created, or whose stock a person took over,
  #   from the shop's entry in-production to its entry warehouse-china,
  #   where the supplier's listing says that the goods are in stock
  #   (Imports::GoodsArrived). No other value is written over, nothing goes
  #   back, and a plan that is blocked does not hold it back
  #   (WarehousePlace.moves?);
  # * a discount a person entered (Discount), for a product of either
  #   origin: the regular price less the amount as the price and the
  #   regular price as the compare-at price, followed while the discount is
  #   on, and the regular price back without a compare-at price once it is
  #   over (Discounts::Policy). It is the one way a run lowers a price, and
  #   the one price it writes of a product the shop had. Its end is always
  #   written; for a product the import created its start and its follow
  #   wait for a plan nothing blocks, and for one the shop had the plan
  #   plays no part (owner, 2026-12-13). What the run wrote is recorded on
  #   the discount at once; a price or compare-at price the run did not
  #   write is never overwritten.
  #
  # A refill rests on a reading of the supplier's listing that is at most
  # STOCK_REFILL_READING_MINUTES old; an older one is read again first,
  # through the synchronisation, and a listing that cannot be read gets no
  # refill. A refill also needs a plan nothing blocks, but for the hold
  # "stock_only" of a product taken in for its stock alone (owner,
  # 2026-12-24, #51), and for the open review of a product that is active in
  # the shop (owner, 2026-12-30, #182; ProductPlan::Plan#refills?): both keep
  # everything else of the product back, and nothing here writes it. Lowering and the
  # owner's own units need neither: the import is the authority for the
  # stock (owner, 2026-12-08). A lowering for a listing that sold out, closed
  # or is gone rests on the last reading, and reads nothing (owner,
  # 2026-12-11, confirmed 2026-12-13: closed and gone are like sold out). It
  # works from the shop's variants, so it reaches an excluded product too:
  # one whose listing is gone is excluded (supplier_delisted).
  #
  # A stock a person gave back (Imports::Decisions#give_stock_back) follows
  # no rule: the run undoes what the import changed, once, and the stock is
  # the shop's again. It needs neither the supplier nor a plan.
  #
  # A stock write is recorded on the variant before it is sent, committed on
  # its own, and taken back once the shop answered. One without an answer
  # is never simply sent again: a later reading settles it
  # (ShopVariant#stock_sent!).
  #
  # Told `values: false`, it sends the stock, and "Released in China" where
  # the goods arrived, and nothing else: no price, cost or discount is asked
  # for, no other warehouse location is written, and the note values_left
  # says so. The scheduled run keeps the stock that way where the owner
  # released it (Imports::Automation::Maintenances, #30, #168). By itself it
  # writes the warehouse location once for the goods that arrived, and tries
  # a write that did not get there a few times, on other days
  # (ShopProduct#place_by_itself?). Whatever becomes of that step says
  # nothing of the stock (ScheduledMaintenance#doubt?).
  #
  # Told `values: :by_itself` (BY_ITSELF), it leaves the stock alone, reads
  # no level of it, and writes what the default writes beside it: the prices,
  # the cost and the discounts, and the warehouse location a person set on
  # the product's page. The scheduled run writes them that way where the
  # owner released it (Imports::Automation::Prices, #30, part 2), in a run
  # apart from the stock's, so that no price holds a stock write back. By
  # itself it writes less than a person's run (as built):
  #
  # * the price, the cost and the warehouse location of a product the import
  #   created only where the import keeps its stock;
  # * a cost and a warehouse location only over what the import itself wrote
  #   last (ShopPush.costs_sent_to, .places_sent_to): another value is a
  #   person's or another app's, and stays (cost_kept, place_kept);
  # * of the warehouse location only what a person set on the product's page.
  #   "Released in China" for goods that arrived is the stock run's, and is
  #   never written here (#by_itself_place).
  #
  # Like every push it is a dry run unless it was built to write, and a
  # write sends exactly what the dry run it confirms showed. What was sent
  # is read back.
  module Maintenance
    MAINTAIN = "maintain".freeze
    # What the ledger calls the write the stock rule asked for.
    # Every reason Stock::Policy writes for needs its entry here and in the
    # check constraint stock_entries_reason_known: a missing one fails after
    # the shop accepted the write.
    ENTRY_REASONS = {
      "own_goods" => "own_goods", "refill" => "refill", "cut_back" => "cut_back", "nothing_to_offer" => "cut_back", "sold_out" => "sold_out",
      "listing_closed" => "listing_closed", "put_back" => "put_back"
    }.freeze
    # The shop's answer when the number changed after it was read.
    STALE = "CHANGE_FROM_QUANTITY_STALE".freeze
    # The shop's answer when the warehouse location changed after it was read
    # (metafieldsSet with a compareDigest, API version 2026-10): nothing of the call is saved.
    PLACE_STALE = "STALE_OBJECT".freeze
    # What a run that keeps the stock alone (values: false) says it left.
    REVIEW_OPEN = "The product's review is open: its stock is kept, a refill included. No price or cost is written, and no discount is started or followed.".freeze
    VALUES_LEFT = "This run keeps the stock, and sets the warehouse location to \"Released in China\" where goods in production arrived: price, cost and discounts are left as they are; " \
                  "a person's maintenance run writes them.".freeze
    # values: the scheduled run's run of the prices, which leaves the stock alone.
    BY_ITSELF = :by_itself
    # values: such a run that ends discounts and does nothing else, after the
    # stock's writes of the scheduled run ended with a doubt.
    ENDS_ALONE = :ends_alone
    ENDS_ALONE_DETAIL = "The stock's writes of this scheduled run ended early: this run ends the discounts that are over, and writes nothing else of the prices.".freeze
    # What such a run says it left, always, whatever stopped it: it is how its
    # rows are told from those of the stock (ShopPush.keeping_stock).
    STOCK_LEFT = "stock_left".freeze
    STOCK_LEFT_DETAIL = "This run writes prices, cost, discounts and a warehouse location a person set, and leaves the stock as it is: the scheduled run keeps it in a run of its own.".freeze
    # The namespace of the idempotency keys of stock writes: one key per run and inventory item.
    KEYS = "0c6b1f4e-8a52-4d1b-9f37-6e2a9d0b5c18".freeze

    # One mutation the run would send, and what follows when the shop accepted it.
    Intent = Data.define(:name, :document, :variables, :payload, :about, :after, :before) do
      def initialize(before: nil, **rest) = super

      def comparable = [ name, Document.name(document), JSON.parse(JSON.generate(variables.except("key"))) ]
    end

    # What a discount makes of one variant's input: its price and compare-at
    # price (nil removes it), or nothing where it waits, stops or wants
    # nothing (Discounts::Policy). In words, for a dry run, and for the log.
    # shop: the variant as the shop had it.
    DiscountWrite = Data.define(:discount, :decision, :input, :about, :shop) do
      def initialize(shop: nil, **rest) = super
    end
    DISCOUNT_CHANGES = { "start" => "starts", "follow" => "follows", "end" => "ends" }.freeze
    DISCOUNTS_DONE = { "start" => "started", "follow" => "followed", "end" => "ended" }.freeze

    # A step the shop refused because what it had read had changed: nothing was written, and nothing is in doubt.
    def self.stale?(step)
      code = step["name"] == WarehousePlace::STEP ? PLACE_STALE : STALE
      step["status"] == "refused" && Array(step["errors"]).any? && step["errors"].all? { |error| error["code"] == code }
    end

    # Reads the listings again, through the synchronisation: its lock, its
    # throttle, the robots policy. Returns the SyncRun of each supplier, a
    # skipped one where another synchronisation held its lock.
    def self.read_listings(product_ids)
      Product.where(id: product_ids).includes(:supplier).group_by(&:supplier).filter_map do |supplier, products|
        next unless supplier.active?

        Synchronization::Runner.new(supplier, mode: "refresh", trigger: "shop_push", options: { product_ids: products.map(&:id), detail_limit: products.size }).call
      end
    end

    private

    def maintenance(plan)
      return finish("blocked", nil) if blocked?

      link = @prepared.shop_product or return refuse_alone("nothing_to_maintain", "The shop has no product for this one yet: push it first.")
      location = references.stock_location&.shop_id
      return refuse_alone("stock_location_unclear", "The shop has not exactly one active location of its own: no stock is written.") if location.nil? && !by_itself?

      state = ProductState.read(link.shopify_product_id, client: @client)
      @shop_status = state&.status
      place_read(state)
      return refuse_alone("shop_product_missing", "The shop no longer has #{link.shopify_product_id}: nothing is written, and nothing is created again.") if state.nil?

      ready, refills = !plan.blocked?, plan.refills?
      # The plan knows the status an earlier push read; this run has just read it.
      review = plan.blockers.any? { |problem| problem.code == ProductPlan::REVIEW_OPEN }
      refills &&= state.status == ProductState::ACTIVE if review
      if ends_alone? then note("prices_wait", ENDS_ALONE_DETAIL)
      elsif by_itself? then note("prices_wait", prices_wait(plan)) unless ready || link.existing?
      else
        note("plan_blocked", plan_blocked(plan, link)) unless refills
        note("review_open", REVIEW_OPEN) if @values && refills && link.created? && review
      end
      pairs = plan.variants.any? ? Completion.call(plan, state, references: references).variants : {}
      # Taken in for its stock alone (#51): a person said which variant is which, and one they left to the shop stays there.
      Stock::Mapping.from_reading!(@prepared, plan, state, pairs) if pairs.any? && !@prepared.stock_only?

      link.reload
      intents = by_itself? ? [] : stock_intents(link, location, refills)
      intents += value_intents(link, plan, state, pairs, ready) if @values
      intents += by_itself? ? by_itself_place(link, plan, state, ready) : place_intents(link, plan, state, ready)
      note("values_left", VALUES_LEFT) unless @values
      unless @write
        intents.each { |intent| step(intent.name, "planned", operation: Document.name(intent.document), variables: intent.variables, about: intent.about) }
        return finish("planned", nil)
      end

      if @confirms && !as_shown?(intents)
        blocker("preview_outdated", "The stock or the values the shop has are not what the preview showed (a sale, a purchase, a new reading): check again.")
        return finish("blocked", nil)
      end
      intents.each { |intent| send_intent(intent) }
      finish(maintained(state.id, location), nil)
    end

    # Whether this is the scheduled run's run of the prices.
    def by_itself? = @values == BY_ITSELF || ends_alone?
    def ends_alone? = @values == ENDS_ALONE

    # Whether the plan's price, cost and warehouse location may be written.
    def plan_values?(link, ready) = !ends_alone? && link.created? && ready && (!by_itself? || link.stock_kept?)

    # What waits in a run of the prices while something blocks the plan.
    def prices_wait(plan)
      "Something blocks the plan (#{plan.blockers.map(&:code).uniq.join(', ')}): no price, cost or warehouse location is written, and no discount is started or followed. The end of a discount is."
    end

    # Whether the steps are those of the dry run the write rests on. In a run
    # that keeps the stock alone the warehouse location never holds a stock
    # write back: where only that step is not what the dry run showed (a
    # person set it, a reading failed in between), it is left out here, and
    # the stock goes. The next run looks at it again.
    def as_shown?(intents)
      shown = confirmed_steps
      return true if intents.map(&:comparable) == shown
      return false if @values || intents.none? { |intent| intent.name == "stock" }

      intents.reject! { |intent| intent.name == WarehousePlace::STEP && shown.exclude?(intent.comparable) }
      shown.reject! { |step| step.first == WarehousePlace::STEP && intents.none? { |intent| intent.comparable == step } }
      intents.map(&:comparable) == shown
    end

    # after gets the shop's answer, or nil where it refused and wrote nothing;
    # where the answer is not known, nothing follows.
    def send_intent(intent)
      intent.before&.call
      answer = mutate(intent.name, intent.document, intent.variables, intent.payload, about: intent.about)
      intent.after&.call(answer) if answer || @steps.last["status"] == "refused" || @refused_unheard
    end

    # What waits for a plan nothing blocks, and what does not: the price of
    # a product the shop had is never written but for a discount, and a
    # discount does not wait for its plan (#discount_moves?).
    # What was not read of the shop is told in full: nothing else says it.
    def plan_blocked(plan, link)
      codes = (plan.blockers.map(&:code).uniq - [ ProductPlan::STOCK_ONLY ]).join(", ")
      unread = plan.blockers.select { |problem| %w[shop_not_read skus_not_read].include?(problem.code) }.map(&:detail)
      [ what_waits(codes, link), *unread ].join(" ")
    end

    def what_waits(codes, link)
      goes_on = [ "Lowering", "the owner's own units", (link.created? ? "the end of a discount" : "the discounts a person entered") ]
      goes_on << "\"Released in China\" for goods that arrived" if @values || WarehousePlace.held(@prepared).nil?
      goes_on = goes_on.to_sentence(last_word_connector: " and ")
      if link.created?
        "Something blocks the plan (#{codes}): there is no refill, no price or cost is written, and no discount is started or followed. #{goes_on} are."
      else
        "Something blocks the plan (#{codes}): there is no refill. #{goes_on} are written."
      end
    end

    def refuse_alone(code, detail)
      blocker(code, detail)
      finish("blocked", nil)
    end

    def confirmed_steps
      @confirms.steps.select { |entry| entry["status"] == "planned" }.map { |entry| [ entry["name"], entry["operation"], entry["variables"].to_h.except("key") ] }
    end

    def label(variant) = variant.sku || variant.shopify_variant_id

    # --- the stock --------------------------------------------------------------

    # refills: whether the plan lets a refill be written (Plan#refills?).
    def stock_intents(link, location, refills)
      variants = link.shop_variants.includes(:prepared_variant).to_a
      managed, observed = variants.partition(&:managed?)
      note("stock_not_taken_over", "The shop had this product: its stock is the shop's until a person takes it over.") if link.existing? && managed.empty?
      note("stock_not_recorded", "#{observed.size} of the variants the import created are not managed: their starting stock is not known.") if link.created? && observed.any?
      elsewhere, managed = managed.partition { |variant| variant.location_id != location }
      elsewhere.each { |variant| note("stock_location_changed", "#{label(variant)}: the import keeps its stock at #{variant.location_id}, and the shop's location is #{location} now: nothing is written.") }
      # The numbers of the variants whose stock is the shop's are read too:
      # a person takes their stock over on such a reading.
      levels = read_levels(managed + observed, location)
      # What the reading just showed as put back already is the shop's.
      managed = managed.select(&:managed?)
      return [] if managed.empty?

      decisions = decide(managed, levels, refills)
      waiting = decisions.select { |_, (decision, _)| decision.reason == "refill_waits" }.keys
      if refills && waiting.any?
        read_listings(waiting)
        decisions = decide(managed, levels, refills)
      end
      decisions.filter_map do |variant, (decision, supplier)|
        available = levels[variant.inventory_item_id]&.available
        explain(variant, decision, supplier, available, refills)
        stock_intent(variant, decision, available, location) if decision.write?(available)
      end
    end

    def read_levels(variants, location)
      levels = StockLevels.read(variants.map(&:inventory_item_id), location: location, client: @client, now: @now.call)
      variants.each do |variant|
        if !levels.key?(variant.inventory_item_id)
          note("stock_item_missing", "#{label(variant)}: the shop no longer knows the variant's inventory item: nothing is written.")
        elsif (level = levels[variant.inventory_item_id]).nil?
          note("stock_not_at_location", "#{label(variant)}: the shop keeps no stock of it at the location: nothing is written.")
        else
          variant.record_shop_quantity!(level.available, at: level.updated_at, via: "reading", location: location, read_at: @now.call)
        end
      end
      levels
    end

    # { variant => [ Stock::Policy::Decision, Stock::SupplierState ] }
    def decide(variants, levels, refills)
      now = @now.call
      supply = Stock::Supply.new(now: now).for(variants.map(&:prepared_variant))
      age = FeedSettings.stock_refill_reading_minutes.minutes
      variants.to_h do |variant|
        supplier = supply.fetch(variant.prepared_variant_id)
        decision = variant.decision(supplier, available: levels[variant.inventory_item_id]&.available, may_refill: refills && supplier.fresh?(now, age))
        [ variant, [ decision, supplier ] ]
      end
    end

    # The listings behind refills that wait for a reading, read again.
    def read_listings(variants)
      ids = PreparedVariantSource.where(prepared_variant_id: variants.map(&:prepared_variant_id)).joins(:product_variant).distinct.pluck("product_variants.product_id")
      @supplier_reader.call(ids)
    rescue StandardError => e
      EventLog.error("stock.listing_read_failed", prepared_product: @prepared.id, error: e.class.name)
    end

    def explain(variant, decision, supplier, available, refills)
      case decision.reason
      when "refill_waits"
        reason = refills ? "the listing could not be read just now (#{supplier.detail})" : "something blocks the plan"
        note("refill_waits", "#{label(variant)}: a refill is due, and #{reason}: none is written.")
      when "successor_proposed"
        note("successor_proposed", "#{label(variant)}: #{supplier.detail} Nothing is lowered or refilled until the proposal is decided.")
      when "supplier_unknown"
        note("supplier_unknown", "#{label(variant)}: #{supplier.detail} The stock stays as it is.")
      end
    end

    def stock_intent(variant, decision, available, location)
      quantity = { "inventoryItemId" => variant.inventory_item_id, "locationId" => location, "quantity" => decision.target, "changeFromQuantity" => available }
      variables = { "input" => { "name" => "available", "reason" => "correction", "quantities" => [ quantity ] }, "key" => Digest::UUID.uuid_v5(KEYS, "#{@run_id}/#{variant.inventory_item_id}") }
      about = { "sku" => label(variant), "rule" => decision.reason, "from" => available, "to" => decision.target }
      Intent.new(name: "stock", document: Mutations::SET_STOCK, variables: variables, payload: "inventorySetQuantities", about: about,
                 before: -> { variant.stock_sent!(from: available, to: decision.target, reason: ENTRY_REASONS.fetch(decision.reason), run_id: @run_id, by: @by, now: @now.call) }, after: lambda do |answer|
        variant.with_lock do
          # A reading may have settled the write before its answer came (ShopVariant#settle_stock_sent):
          # a row of this run is not entered twice, and stays explained where the shop refused the write after all.
          entered = variant.stock_entries.exists?(run_id: @run_id)
          if answer then variant.stock_answered!
          elsif !entered then variant.stock_refused!(now: @now.call)
          end
          enter(variant, decision, available, location) if answer && !entered
        end
      end)
    end

    # The ledger's row of a write the shop accepted.
    def enter(variant, decision, available, location)
      variant.stock_entries.create!(
          reason: ENTRY_REASONS.fetch(decision.reason), quantity_before: available, quantity_after: decision.target, change: decision.target - available,
          location_id: location, run_id: @run_id, recorded_by: @by, details: { "rule" => decision.reason }, created_at: @now.call
      )
    end

    # --- price and cost -------------------------------------------------------------

    # A variant with a discount gets its price from Discounts::Policy alone;
    # every other variant of a product the import created is raised to the
    # plan's price as before, and never lowered. A product the shop had gets
    # nothing but the price and compare-at price of its discounted variants.
    def value_intents(link, plan, state, pairs, ready)
      discounts = discount_writes(link, plan, state, pairs, ready)
      variants = []
      if plan_values?(link, ready)
        variants = plan.variants.filter_map do |row|
          shop = state.variants.detect { |variant| variant["id"] == pairs[row["key"]] } or next
          change = discounts.key?(shop["id"]) ? discounts[shop["id"]].input.dup : price_change(row, shop)
          change["inventoryItem"] = { "cost" => row["cost"] } if row["cost"] && decimal(row["cost"]) != decimal(shop["cost"]) && cost_ours?(link, row, shop)
          { "id" => shop["id"] }.merge(change) if change.any?
        end
      end
      discounts.each do |id, write|
        variants << { "id" => id }.merge(write.input) if write.input.any? && variants.none? { |variant| variant["id"] == id }
      end
      intents = []
      if variants.any?
        about = { "variants" => variants.map { |variant| variant.except("id").merge("sku" => state.variants.detect { |shop| shop["id"] == variant["id"] }&.dig("sku")).merge(discounts[variant["id"]]&.about.to_h) } }
        written = discounts.values.select { |write| write.input.any? }
        before = -> { discounts_sent(written) } if written.any?
        intents << Intent.new(name: "prices", document: Mutations::UPDATE_VARIANTS, variables: { "productId" => state.id, "variants" => variants }, payload: "productVariantsBulkUpdate", about: about,
                              before: before, after: (->(answer) { record_discounts(written, answer) } if written.any?))
      end
      intents
    end

    # Whether the cost the shop has may be written over: in a person's run
    # always, by itself only where the import wrote it. Where the import never
    # wrote one, only a cost that is missing is written. One it sent without
    # an answer is its own where the shop has exactly it (ShopPush.costs_sent_to).
    def cost_ours?(link, row, shop)
      return true unless by_itself?

      @costs_sent ||= ShopPush.costs_sent_to(link)
      return true if @costs_sent.fetch(shop["id"], [ nil ]).any? { |cost| decimal(cost) == decimal(shop["cost"]) }

      note("cost_kept", "#{row['sku']}: the shop's cost #{shop['cost'] || '(none)'} is not the one the import wrote last, and stays; the plan's is #{row['cost']}.")
      false
    end

    # --- the warehouse location ---------------------------------------------------

    # What the plan of a product the import created names, in a person's run
    # and while nothing blocks it, as ever; else "Released in China" where
    # the goods arrived (#168). A plan that names "In Production" for goods
    # that arrived was made before they did: it is not written, unless a
    # person set that place. By itself nothing is written of a product that is
    # paused or excluded (WarehousePlace.held).
    def place_intents(link, plan, state, ready)
      had = state.metafields.dig(WarehousePlace::KEY, "value")
      entries = place_entries
      field = plan.metafields.detect { |entry| entry["key"] == WarehousePlace::KEY } if @values && link.created? && ready
      planned = Mutations.metafield_value(field) if field && !field["pending"] && field["value"].present?
      return [] unless (planned && planned != had) || (entries && had == entries.from.shop_id)

      arrival = Imports::GoodsArrived.of([ @prepared.id ])[@prepared.id]
      outdated = arrival && entries && planned == entries.from.shop_id && !@prepared.locked?(WarehousePlace::KEY)
      return [ place_intent(link, state, had, planned, field["shows"]) ] if planned && planned != had && !outdated
      return [] unless WarehousePlace.moves?(link, had: had, entries: entries, arrival: arrival)
      return [] unless @values || (WarehousePlace.held(@prepared).nil? && link.place_by_itself?(arrival, now: @now.call))

      [ place_intent(link, state, had, entries.to.shop_id, entries.to.name, rule: WarehousePlace::GOODS_ARRIVED, tries: (arrival unless @values)) ]
    end

    # In a run of the prices by itself: the place a person set on the
    # product's page, over the one the import wrote last and no other. What
    # the listing says of the place is never written here, and "Released in
    # China" for goods that arrived never either, whoever set it: the runs of
    # the stock write it, and count its tries (#168).
    def by_itself_place(link, plan, state, ready)
      return [] unless plan_values?(link, ready) && @prepared.locked?(WarehousePlace::KEY)

      field = plan.metafields.detect { |entry| entry["key"] == WarehousePlace::KEY }
      planned = Mutations.metafield_value(field) if field && !field["pending"] && field["value"].present?
      had = state.metafields.dig(WarehousePlace::KEY, "value")
      return [] if planned.nil? || planned == had
      return [] if WarehousePlace.moves?(link, had: had, entries: place_entries, arrival: Imports::GoodsArrived.of([ @prepared.id ])[@prepared.id])

      unless ShopPush.places_sent_to(link).include?(had)
        note("place_kept", "The shop's warehouse location (\"#{references.entry_by_id(had)&.name || had || 'none'}\") is not the one the import wrote last, and stays; this page has \"#{field['shows']}\".")
        return []
      end
      [ place_intent(link, state, had, planned, field["shows"]) ]
    end

    # What the shop accepted is known at once, whatever the reading after it
    # says. That the shop had "Released in China" only that reading says. The
    # digest of the value just read goes with it: where the shop's value
    # changed since, the shop writes nothing and says so. tries: the arrival
    # an attempt of the scheduled run counts for; one that met a changed value is none.
    def place_intent(link, state, had, value, shows, rule: nil, tries: nil)
      digest = state.metafields.dig(WarehousePlace::KEY, "compareDigest")
      variables = { "metafields" => [ { "namespace" => References::NAMESPACE, "key" => WarehousePlace::KEY, "type" => WarehousePlace::TYPE, "ownerId" => state.id, "value" => value, "compareDigest" => digest } ] }
      about = { "from" => had, "had" => references.entry_by_id(had)&.name, "to" => value, "shows" => shows, "rule" => rule }.compact
      tried = nil
      Intent.new(name: WarehousePlace::STEP, document: Mutations::SET_METAFIELDS, variables: variables, payload: "metafieldsSet", about: about,
                 before: (-> { tried = link.place_tried!(tries, now: @now.call) } if tries),
                 after: lambda do |answer|
                   if answer then link.record_place!(value, released: nil, now: @now.call)
                   elsif tried && Maintenance.stale?(@steps.last) then link.update!(tried)
                   end
                 end)
    end

    # The plan's price where it is above the shop's: a price goes up only.
    def price_change(row, shop)
      plan, had = decimal(row["price"]), decimal(shop["price"])
      return {} if plan.nil? || had.nil?
      return { "price" => row["price"] } if plan > had

      note("price_kept", "#{row['sku']}: the shop's price #{shop['price']} is above the plan's #{row['price']}, and stays: a price goes up only.") if plan < had
      {}
    end

    # --- discounts ------------------------------------------------------------------

    # Open decision 1 of #14, answered by the owner on 2026-12-13: the end
    # of a discount is always written; for a product the shop had, the plan
    # plays no part for discounts. While something blocks the plan of a
    # product the import created, whose regular price is the plan's, a
    # discount is not started or followed and a stop of it is not reported
    # (plan_blocked says so); its end is written all the same, so that a
    # discount that is over does not stay in the shop. One the shop had
    # starts, follows and ends whatever blocks its plan: its price was never
    # the plan's.
    def discount_moves?(decision, link, ready)
      return decision.intent == "end" if ends_alone?

      ready || !link.created? || decision.intent == "end"
    end

    # { the shop's variant ID => DiscountWrite } for each open discount of
    # the product that a run wrote or sent or that is on today, where the shop still
    # has its variant. An entry with an empty input still takes the variant
    # out of the upward-only rule: its price is the discount's.
    def discount_writes(link, plan, state, pairs, ready)
      today = FeedSettings.business_day(@now.call)
      rows = Discount.not_closed.where(shop_variant_id: link.shop_variants.select(:id)).includes(:shop_variant).order(:id)
      rows.select { |discount| discount.written? || discount.unanswered? || discount.on?(today) }.each_with_object({}) do |discount, writes|
        variant = discount.shop_variant
        # Taken in for its stock alone: its price is the shop's as long as its stock is.
        next if @prepared.stock_only? && !variant.managed?

        shop = state.variants.detect { |found| found["id"] == variant.shopify_variant_id }
        if shop.nil?
          note("discount_variant_missing", "#{label(variant)}: the shop no longer has the variant #{variant.shopify_variant_id} the discount of #{ProductPlan.amount(discount.amount_eur)} is for: nothing of it is written.")
          next
        end
        if discount.unanswered? && !answer_found?(discount, today, shop)
          # The variant's price is the discount's: nothing else writes it.
          writes[shop["id"]] = DiscountWrite.new(discount: discount, decision: Discounts::Policy.none, input: {}, about: {})
          next
        end
        # What the reading settled may have been all of it: one that is out of the shop leaves the price to the plan.
        next if discount.closed? || !(discount.written? || discount.on?(today))

        # The plan's price counts only for a product the import created and
        # while nothing blocks the plan: the regular price of one the shop
        # had is its own.
        row = plan.variants.detect { |entry| pairs[entry["key"]] == shop["id"] } if link.created? && ready
        decision = Discounts::Policy.call(
          amount: discount.amount_eur, on: discount.on?(today), shop_price: decimal(shop["price"]), shop_compare_at: decimal(shop["compareAtPrice"]),
          written_regular: discount.regular_price_eur, written_sale: discount.sale_price_eur, plan_price: decimal(row&.dig("price"))
        )
        writes[shop["id"]] = discount_write(discount, decision, link, ready, label(variant), shop)
      end
    end

    # Whether the shop's prices say what became of a write of the discount
    # that got no answer (Discount#settle!). Recorded in a dry run too, as
    # the levels of the stock are: it says what the shop has.
    def answer_found?(discount, today, shop)
      sku, sent = label(discount.shop_variant), discount.sent
      case discount.settle!(today, price: decimal(shop["price"]), compare_at: decimal(shop["compareAtPrice"]), now: @now.call)
      when "waits"
        note("discount_unanswered", "#{sku}: the shop did not answer the last write of the discount, and it may still arrive: nothing of the variant's price is written. Check again in a minute.")
      when "unclear"
        note("discount_changed_in_shop",
             "#{sku}: the run sent the price #{amount_text(sent['price'])} and #{compare_at_text(sent['compare_at'])}, got no answer, and the shop has #{shop['price']} and #{compare_at_text(shop['compareAtPrice'])}, " \
             "which is neither that nor what it had before (#{amount_text(sent['from_price'])} and #{compare_at_text(sent['from_compare_at'])}): nothing is overwritten. Set one of the two in the shop, and the run goes on.")
      else return true
      end
      false
    end

    def amount_text(amount) = ProductPlan.amount(BigDecimal(amount))
    def compare_at_text(amount) = amount ? "the compare-at price #{amount_text(amount)}" : "no compare-at price"

    def discount_write(discount, decision, link, ready, sku, shop)
      nothing = DiscountWrite.new(discount: discount, decision: decision, input: {}, about: {})
      return nothing unless discount_moves?(decision, link, ready)

      note(decision.stop, discount_stop(decision, discount, sku, shop)) if decision.stop
      return nothing unless decision.write?

      input = { "price" => ProductPlan.amount(decision.price), "compareAtPrice" => ProductPlan.amount(decision.compare_at) }
      about = { "discount" => { "change" => DISCOUNT_CHANGES.fetch(decision.intent), "amount" => ProductPlan.amount(discount.amount_eur), "regular" => ProductPlan.amount(decision.regular), "last_day" => discount.ends_on&.iso8601 }.compact }
      DiscountWrite.new(discount: discount, decision: decision, input: input, about: about, shop: shop)
    end

    def discount_stop(decision, discount, sku, shop)
      amount = ProductPlan.amount(discount.amount_eur)
      case decision.stop
      when "compare_at_in_shop"
        "#{sku}: the shop has the compare-at price #{shop['compareAtPrice']} (a discount made by hand?): the discount of #{amount} does not start, and nothing of the variant's price is written, until it is removed in the shop."
      when "discount_not_below_price"
        "#{sku}: the discount of #{amount} is not below the regular price #{ProductPlan.amount(decision.regular)}: nothing of the variant's price is written."
      when "discount_changed_in_shop"
        "#{sku}: the run wrote the price #{ProductPlan.amount(discount.sale_price_eur)} and the compare-at price #{ProductPlan.amount(discount.regular_price_eur)}, " \
          "and the shop has #{shop['price']} and #{shop['compareAtPrice'] || 'no compare-at price'}: nothing is overwritten. Set the two in the shop as the run wrote them, and the run goes on."
      end
    end

    # Right before the call is sent, committed: an answer that is lost, or a
    # process that dies, leaves what the next reading is compared with.
    def discounts_sent(writes)
      now = @now.call
      Discount.transaction do
        writes.each { |write| write.discount.sent!(write.decision, from_price: decimal(write.shop["price"]), from_compare_at: decimal(write.shop["compareAtPrice"]), run_id: @run_id, now: now) }
      end
    end

    # Right after the shop answered, before it is read back, as the ledger
    # of the stock is: the row keeps what the run wrote, so that a shop that
    # does not show it stops the next run (discount_changed_in_shop). answer:
    # nil where the shop refused and wrote nothing.
    def record_discounts(writes, answer)
      now = @now.call
      writes.each do |write|
        discount, decision = write.discount, write.decision
        next discount.not_taken!(now: now) unless answer

        discount.took!(FeedSettings.business_day(now), at: now)
        EventLog.info("shopify.discount", prepared_product: @prepared.id, shop_variant: discount.shop_variant.shopify_variant_id, change: DISCOUNTS_DONE.fetch(decision.intent))
      end
    end

    # --- reading back ---------------------------------------------------------------

    # A warehouse location that was not written fails the run like any other
    # step; what was written of the stock is read back all the same. Where the
    # shop does not show that, the run is incomplete whatever became of the
    # warehouse location: a write that may be wrong is never taken for one
    # that did not arrive (decision D of #30).
    def maintained(product_id, location)
      stale = @steps.select { |entry| Maintenance.stale?(entry) }
      broken = @steps.select { |entry| Push::FAILED.include?(entry["status"]) } - stale
      return "failed" if broken.any? { |entry| entry["name"] != WarehousePlace::STEP }

      stale.each { |entry| stale_note(entry) }
      differences = stock_read_back(location) + values_read_back(product_id)
      differences.each { |difference| note("differs_after_write", difference) }
      return "failed" if broken.any? && differences.empty?

      place_shown?(product_id) && stale.empty? && differences.empty? ? "done" : "incomplete"
    end

    def stale_note(entry)
      if entry["name"] == WarehousePlace::STEP
        note("warehouse_location_changed_meanwhile", "The shop's warehouse location changed after it was read, and nothing was written over it (\"#{entry.dig('about', 'shows')}\" was due). Check again.")
      else
        note("stock_changed_meanwhile", "#{entry.dig('about', 'sku')}: the shop's number changed after it was read (a sale?), and nothing was written. Check again.")
      end
    end

    # The warehouse location the run wrote, read back by itself: a reading
    # that fails, or shows another, says nothing of what was read back before it.
    def place_shown?(product_id)
      sent = @steps.detect { |entry| entry["name"] == WarehousePlace::STEP && entry["status"] == "ok" } or return true
      wrote = sent.dig("variables", "metafields", 0, "value")
      found = WarehousePlace.read([ product_id ], client: @client)
      @prepared.shop_product.record_place!(found[product_id], released: place_entries&.to&.shop_id, now: @now.call) if found.key?(product_id)
      return true if found[product_id] == wrote

      note("warehouse_location_not_shown", "The shop does not show the warehouse location the run wrote (\"#{sent.dig('about', 'shows')}\").")
      false
    rescue Shopify::Error => e
      note("warehouse_location_not_shown", "Whether the shop shows the warehouse location the run wrote (\"#{sent.dig('about', 'shows')}\") could not be read: #{e.message}")
      false
    end

    def stock_read_back(location)
      written = @steps.select { |entry| entry["name"] == "stock" && entry["status"] == "ok" }
      return [] if written.empty?

      items = written.map { |entry| entry.dig("variables", "input", "quantities", 0, "inventoryItemId") }
      levels = StockLevels.read(items, location: location, client: @client, now: @now.call)
      written.filter_map do |entry|
        item = entry.dig("variables", "input", "quantities", 0, "inventoryItemId")
        level = levels[item]
        ShopVariant.find_by(inventory_item_id: item)&.record_shop_quantity!(level.available, at: level.updated_at, via: "push", location: location, read_at: @now.call) if level
        next if level&.available == entry.dig("about", "to")

        "stock (#{entry.dig('about', 'sku')}): the shop has #{level ? level.available : 'no stock'} after the write, the run wrote #{entry.dig('about', 'to')}."
      end
    end

    def values_read_back(product_id)
      sent = @steps.select { |entry| entry["name"] == "prices" && entry["status"] == "ok" }
      return [] if sent.empty?

      state = ProductState.read(product_id, client: @client) or return [ "The shop's product is gone after the write." ]
      sent.flat_map do |entry|
        entry.dig("variables", "variants").filter_map do |variant|
          shop = state.variants.detect { |found| found["id"] == variant["id"] }
          # A compare-at price the run removed is compared too: none is a value.
          wrong = (variant.key?("price") && decimal(shop&.dig("price")) != decimal(variant["price"])) ||
                  (variant.key?("compareAtPrice") && (shop.nil? || decimal(shop["compareAtPrice"]) != decimal(variant["compareAtPrice"]))) ||
                  (variant.key?("inventoryItem") && decimal(shop&.dig("cost")) != decimal(variant.dig("inventoryItem", "cost")))
          what = variant.key?("compareAtPrice") ? "price, compare-at price or cost" : "price or cost"
          "#{what} (#{shop&.dig('sku') || variant['id']}) is not what the run wrote." if wrong
        end
      end
    end

    def decimal(value)
      BigDecimal(value.to_s)
    rescue ArgumentError
      nil
    end
  end
end
