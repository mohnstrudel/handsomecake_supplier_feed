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
  #   where the plan says another.
  #
  # A refill rests on a reading of the supplier's listing that is at most
  # STOCK_REFILL_READING_MINUTES old; an older one is read again first,
  # through the synchronisation, and a listing that cannot be read gets no
  # refill. A refill also needs a plan nothing blocks. Lowering and the
  # owner's own units need neither: the import is the authority for the
  # stock (owner, 2026-12-08).
  #
  # Like every push it is a dry run unless it was built to write, and a
  # write sends exactly what the dry run it confirms showed. What was sent
  # is read back.
  module Maintenance
    MAINTAIN = "maintain".freeze
    # What the ledger calls the write the stock rule asked for.
    ENTRY_REASONS = { "own_goods" => "own_goods", "refill" => "refill", "cut_back" => "cut_back", "nothing_to_offer" => "cut_back", "sold_out" => "sold_out" }.freeze
    # The shop's answer when the number changed after it was read.
    STALE = "CHANGE_FROM_QUANTITY_STALE".freeze
    # The namespace of the idempotency keys of stock writes: one key per run and inventory item.
    KEYS = "0c6b1f4e-8a52-4d1b-9f37-6e2a9d0b5c18".freeze

    # One mutation the run would send, and what follows when the shop accepted it.
    Intent = Data.define(:name, :document, :variables, :payload, :about, :after) do
      def comparable = [ name, Document.name(document), JSON.parse(JSON.generate(variables.except("key"))) ]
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
      return refuse_alone("stock_location_unclear", "The shop has not exactly one active location of its own: no stock is written.") if location.nil?

      state = ProductState.read(link.shopify_product_id, client: @client)
      @shop_status = state&.status
      return refuse_alone("shop_product_missing", "The shop no longer has #{link.shopify_product_id}: nothing is written, and nothing is created again.") if state.nil?

      ready = !plan.blocked?
      unless ready
        note("plan_blocked", "Something blocks the plan (#{plan.blockers.map(&:code).uniq.join(', ')}): there is no refill, and no price, cost or warehouse location is written. Lowering and the owner's own units are.")
      end
      pairs = plan.variants.any? ? Completion.call(plan, state, references: references).variants : {}
      Stock::Mapping.from_reading!(@prepared, plan, state, pairs) if pairs.any?

      intents = stock_intents(link.reload, location, ready) + value_intents(link, plan, state, pairs, ready)
      instalment_note(state)
      unless @write
        intents.each { |intent| step(intent.name, "planned", operation: Document.name(intent.document), variables: intent.variables, about: intent.about) }
        return finish("planned", nil)
      end

      if @confirms && intents.map(&:comparable) != confirmed_steps
        blocker("preview_outdated", "The stock or the values the shop has are not what the preview showed (a sale, a purchase, a new reading): check again.")
        return finish("blocked", nil)
      end
      intents.each { |intent| (answer = mutate(intent.name, intent.document, intent.variables, intent.payload, about: intent.about)) && intent.after&.call(answer) }
      finish(maintained(state.id, location), nil)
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

    def stock_intents(link, location, ready)
      variants = link.shop_variants.includes(:prepared_variant).to_a
      managed, observed = variants.partition(&:managed?)
      note("stock_not_taken_over", "The shop had this product: its stock is the shop's until a person takes it over.") if link.existing? && managed.empty?
      note("stock_not_recorded", "#{observed.size} of the variants the import created are not managed: their starting stock is not known.") if link.created? && observed.any?
      elsewhere, managed = managed.partition { |variant| variant.location_id != location }
      elsewhere.each { |variant| note("stock_location_changed", "#{label(variant)}: the import keeps its stock at #{variant.location_id}, and the shop's location is #{location} now: nothing is written.") }
      # The numbers of the variants whose stock is the shop's are read too:
      # a person takes their stock over on such a reading.
      levels = read_levels(managed + observed, location)
      return [] if managed.empty?

      decisions = decide(managed, levels, ready)
      waiting = decisions.select { |_, (decision, _)| decision.reason == "refill_waits" }.keys
      if ready && waiting.any?
        read_listings(waiting)
        decisions = decide(managed, levels, ready)
      end
      decisions.filter_map do |variant, (decision, supplier)|
        available = levels[variant.inventory_item_id]&.available
        explain(variant, decision, supplier, available, ready)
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
    def decide(variants, levels, ready)
      now = @now.call
      supply = Stock::Supply.new(now: now).for(variants.map(&:prepared_variant))
      age = FeedSettings.stock_refill_reading_minutes.minutes
      variants.to_h do |variant|
        supplier = supply.fetch(variant.prepared_variant_id)
        decision = Stock::Policy.call(
          purchased: variant.purchased, offered: variant.offered, available: levels[variant.inventory_item_id]&.available,
          supplier: supplier, may_refill: ready && supplier.fresh?(now, age)
        )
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

    def explain(variant, decision, supplier, available, ready)
      case decision.reason
      when "refill_waits"
        reason = ready ? "the listing could not be read just now (#{supplier.detail})" : "something blocks the plan"
        note("refill_waits", "#{label(variant)}: a refill is due, and #{reason}: none is written.")
      when "listing_closed"
        note("listing_closed", "#{label(variant)}: #{supplier.detail} The stock stays as it is and is not refilled until a person says the listing is sold out or the supplier shows it again.")
      when "supplier_unknown"
        note("supplier_unknown", "#{label(variant)}: #{supplier.detail} The stock stays as it is.")
      end
    end

    def stock_intent(variant, decision, available, location)
      quantity = { "inventoryItemId" => variant.inventory_item_id, "locationId" => location, "quantity" => decision.target, "changeFromQuantity" => available }
      variables = { "input" => { "name" => "available", "reason" => "correction", "quantities" => [ quantity ] }, "key" => Digest::UUID.uuid_v5(KEYS, "#{@run_id}/#{variant.inventory_item_id}") }
      about = { "sku" => label(variant), "rule" => decision.reason, "from" => available, "to" => decision.target }
      Intent.new(name: "stock", document: Mutations::SET_STOCK, variables: variables, payload: "inventorySetQuantities", about: about, after: lambda do |_answer|
        variant.stock_entries.create!(
          reason: ENTRY_REASONS.fetch(decision.reason), quantity_before: available, quantity_after: decision.target, change: decision.target - available,
          location_id: location, run_id: @run_id, recorded_by: @by, details: { "rule" => decision.reason }, created_at: @now.call
        )
      end)
    end

    # --- price, cost, warehouse location ------------------------------------------

    def value_intents(link, plan, state, pairs, ready)
      return [] unless link.created? && ready

      variants = plan.variants.filter_map do |row|
        shop = state.variants.detect { |variant| variant["id"] == pairs[row["key"]] } or next
        change = {}
        if decimal(row["price"]) && decimal(shop["price"]) && decimal(row["price"]) > decimal(shop["price"])
          change["price"] = row["price"]
        elsif decimal(row["price"]) && decimal(shop["price"]) && decimal(row["price"]) < decimal(shop["price"])
          note("price_kept", "#{row['sku']}: the shop's price #{shop['price']} is above the plan's #{row['price']}, and stays: a price goes up only.")
        end
        change["inventoryItem"] = { "cost" => row["cost"] } if row["cost"] && decimal(row["cost"]) != decimal(shop["cost"])
        { "id" => shop["id"] }.merge(change) if change.any?
      end
      intents = []
      if variants.any?
        about = { "variants" => variants.map { |variant| variant.except("id").merge("sku" => state.variants.detect { |shop| shop["id"] == variant["id"] }&.dig("sku")) } }
        intents << Intent.new(name: "prices", document: Mutations::UPDATE_VARIANTS, variables: { "productId" => state.id, "variants" => variants }, payload: "productVariantsBulkUpdate", about: about, after: nil)
      end
      field = plan.metafields.detect { |entry| entry["key"] == "warehouse_location" }
      return intents if field.nil? || field["pending"] || field["value"].blank?

      value = Mutations.metafield_value(field)
      had = state.metafields.dig("warehouse_location", "value")
      return intents if had == value

      variables = { "metafields" => [ field.slice("namespace", "key", "type").merge("ownerId" => state.id, "value" => value) ] }
      intents << Intent.new(name: "warehouse_location", document: Mutations::SET_METAFIELDS, variables: variables, payload: "metafieldsSet", about: { "from" => had, "to" => value, "shows" => field["shows"] }, after: nil)
    end

    # A pre-order that is in stock now stays in Seal's group: a person takes it out there.
    def instalment_note(state)
      return unless @prepared.warehouse_location == Imports::WarehouseLocation::WAREHOUSE_CHINA && state.selling_plan_groups.any?

      note("still_in_instalment_plan", "The goods are in stock now, and the shop's product is still in #{state.selling_plan_groups.map { |group| "\"#{group['name']}\"" }.join(', ')}: a person takes it out in Seal if it should not be.")
    end

    # --- reading back ---------------------------------------------------------------

    def maintained(product_id, location)
      stale = @steps.select { |entry| entry["status"] == "refused" && Array(entry["errors"]).any? && entry["errors"].all? { |error| error["code"] == STALE } }
      return "failed" if @steps.any? { |entry| Push::FAILED.include?(entry["status"]) && !stale.include?(entry) }

      stale.each { |entry| note("stock_changed_meanwhile", "#{entry.dig('about', 'sku')}: the shop's number changed after it was read (a sale?), and nothing was written. Check again.") }
      differences = stock_read_back(location) + values_read_back(product_id)
      differences.each { |difference| note("differs_after_write", difference) }
      stale.empty? && differences.empty? ? "done" : "incomplete"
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
      sent = @steps.select { |entry| %w[prices warehouse_location].include?(entry["name"]) && entry["status"] == "ok" }
      return [] if sent.empty?

      state = ProductState.read(product_id, client: @client) or return [ "The shop's product is gone after the write." ]
      sent.flat_map do |entry|
        if entry["name"] == "prices"
          entry.dig("variables", "variants").filter_map do |variant|
            shop = state.variants.detect { |found| found["id"] == variant["id"] }
            wrong = (variant.key?("price") && decimal(shop&.dig("price")) != decimal(variant["price"])) ||
                    (variant.key?("inventoryItem") && decimal(shop&.dig("cost")) != decimal(variant.dig("inventoryItem", "cost")))
            "price or cost (#{shop&.dig('sku') || variant['id']}) is not what the run wrote." if wrong
          end
        else
          value = entry.dig("variables", "metafields", 0, "value")
          state.metafields.dig("warehouse_location", "value") == value ? [] : [ "warehouse_location is not what the run wrote." ]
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
