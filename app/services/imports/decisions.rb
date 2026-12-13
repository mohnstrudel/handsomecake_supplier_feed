module Imports
  # What a person decides about a prepared product: corrections, holds, the
  # end of a review, a decision about an image, which product of the shop it
  # is or is not. Every decision is written to
  # the log (import_decisions) with who made it, and the product's state is
  # worked out again at once. No step runs here and no model is asked.
  #
  #   Imports::Decisions.new(prepared, by: admin.email).correct(character: "Satoru Gojo")
  #
  # A decision waits for nothing: when another process is preparing the
  # product at that moment, Imports::Busy is raised and nothing is changed.
  class Decisions
    # Fields that are set together are handed back together.
    COMPANIONS = { "release_date" => "release_date_basis" }.freeze
    # The step that writes a field, for the fields another step than
    # "identity" (a product's) or "variants" (a variant's) writes.
    STEP_OF = {
      "franchise_id" => "franchise", "copy" => "copy", "translations" => "translation", "sku" => "identity", "price_eur" => "pricing",
      "manual_shipping_cost_eur" => "pricing"
    }.freeze

    def initialize(prepared, by:)
      @prepared = prepared
      @by = by.to_s.presence or raise ArgumentError, "A decision needs a name."
    end

    # Sets fields of the product and locks them against later runs. Only
    # fields whose value differs are touched. Returns their names.
    def correct(attributes)
      change("correct") do
        changed = differing(@prepared, attributes)
        @prepared.correct(changed)
        @prepared.save!
        changed.empty? ? nil : { "fields" => changed.keys }
      end
    end

    def correct_variant(variant, attributes)
      own!(variant, @prepared.variants)
      change("correct_variant") do
        changed = differing(variant, attributes)
        check_shipping!(variant, changed["manual_shipping_cost_eur"]) if changed.key?("manual_shipping_cost_eur")
        variant.correct(changed)
        variant.save!
        changed.empty? ? nil : { "variant" => variant.variant_key, "fields" => changed.keys }
      end
    end

    # Hands a field back to the automatic preparation. Its value stays until
    # the step that owns it runs again.
    def unlock(field, variant: nil)
      record = variant ? own!(variant, @prepared.variants) : @prepared
      change("unlock") do
        next nil unless record.locked?(field)

        record.unlock(field, *COMPANIONS[field.to_s])
        record.save!
        # The step has to write the field again, also when its input is what
        # it was before the correction.
        owner = STEP_OF.fetch(field.to_s) { variant ? "variants" : "identity" }
        @prepared.steps.where(name: owner).update_all(input_fingerprint: nil)
        { "field" => field.to_s, "variant" => variant&.variant_key }.compact
      end
    end

    # decision: "approved", "excluded" or nil to take a decision back.
    def decide_image(image, decision)
      own!(image, @prepared.images)
      raise Error, (decision == "approved" && image.approval_refusal) || "Unknown decision." unless image.decision_allowed?(decision)

      change("image_decision") do
        next nil if image.decision == decision

        image.decide(decision, by: @by).save!
        { "image" => image.product_image_id, "sha256" => image.sha256, "decision" => decision || "withdrawn", "reviewed" => image.reviewed_status }
      end
    end

    # Ends a review: accepts every open reason that can be accepted and
    # clears a request for a review. Reasons that name something missing
    # stay; the product is ready only when nothing is open.
    def finish_review
      change("finish_review") do
        open = @prepared.open_review_reasons.select { |entry| State::ACKNOWLEDGEABLE.include?(entry["code"]) }
        at = Time.current.utc.iso8601
        accepted = open.map { |entry| entry.slice("code", "step", "detail").merge("by" => @by, "at" => at) }
        next nil if accepted.empty? && @prepared.review_note.blank?

        @prepared.update!(acknowledged_reasons: @prepared.acknowledged_reasons + accepted, review_note: nil)
        { "accepted" => accepted.map { |entry| entry["code"] } }
      end
    end

    # Asks for a review, with what the person wants looked at.
    def flag(note)
      note = note.to_s.squish.presence || "Flagged for review."
      change("flag") do
        @prepared.update!(review_note: note.truncate(500))
        { "note" => @prepared.review_note }
      end
    end

    def pause(note = nil) = hold("paused", note)
    def exclude(note = nil) = hold("excluded", note)

    # Ends a pause or a person's exclusion.
    def release
      change("release") do
        next nil unless @prepared.held?

        was = @prepared.hold
        @prepared.update!(hold: nil, hold_note: nil)
        { "was" => was }
      end
    end

    # Says which product of the shop this one is. From then on the import
    # completes that product and creates no second one. id: the product's
    # number or gid; basis: how it was recognised (ShopProduct::BASES).
    def link_shop_product(id, title: nil, basis: "manual")
      id = ShopProduct.gid(id)
      raise Error, "\"#{id}\" is not a product of the shop." unless id.match?(ShopProduct::ID)
      raise Error, "Unknown basis." unless ShopProduct::BASES.include?(basis.to_s)

      change("link_shop_product") do
        link = @prepared.shop_product
        next nil if link&.shopify_product_id == id
        raise Error, "The product is linked to #{link.shopify_product_id} already. Remove that link first." if link
        # Two decisions that contradict each other: neither is removed silently.
        raise Error, "#{id} was said to be another statue than this product. Take that back first." if @prepared.other_statues.exists?(shopify_product_id: id)

        other = ShopProduct.find_by(shopify_product_id: id)
        raise Error, "Prepared product #{other.prepared_product_id} is linked to this product of the shop." if other

        @prepared.create_shop_product!(shopify_product_id: id, origin: "existing", basis: basis.to_s, title: title.to_s.squish.presence, linked_by: @by)
        { "shop_product" => id, "basis" => basis.to_s }
      end
    end

    # Takes a link back that a person or a match made. A product the import
    # created keeps its link: without it the product would be created again.
    def unlink_shop_product
      change("unlink_shop_product") do
        link = @prepared.shop_product or next nil
        raise Error, "The import created this product in the shop: the link stays." if link.created?
        # What the import knows of the variants' stock rests on the link.
        if link.shop_variants.any? { |variant| variant.managed? || variant.stock_entries.exists? || variant.purchases.exists? }
          raise Error, "The stock of this product was taken over, or purchases were recorded for it: the link stays."
        end
        # A discount rests on the variant it is for, and so does the price a run put back.
        raise Error, "A discount was entered for a variant of this product: the link stays." if link.shop_variants.any? { |variant| variant.discounts.exists? }

        link.shop_variants.each(&:destroy!)
        link.shop_variants.reset
        link.destroy!
        @prepared.association(:shop_product).reset
        { "shop_product" => link.shopify_product_id }
      end
    end

    # Says that a product of the shop is another statue than this one
    # (owner, 2026-12-09): that the shop has it no longer stands in the way
    # of creating this product (docs/SHOPIFY.md). Nothing else lifts that.
    # id: the shop's product; title and basis: what it was called and how
    # it was found; skus: this product's SKUs the shop's product has. They
    # are taken for this product, which gets a numbered SKU on its next
    # preparation (Imports::SkuAssignment).
    def declare_other_statue(id, basis:, title: nil, skus: [])
      id = ShopProduct.gid(id)
      raise Error, "\"#{id}\" is not a product of the shop." unless id.match?(ShopProduct::ID)
      raise Error, "Unknown basis." unless OtherStatue::BASES.include?(basis.to_s)

      change("declare_other_statue") do
        if @prepared.shop_product&.shopify_product_id == id
          raise Error, "The product is linked to #{id}: that is this product, not another statue. Remove the link first."
        end
        next nil if @prepared.other_statues.exists?(shopify_product_id: id)

        skus = Array(skus).filter_map { |sku| sku.to_s.strip.presence }.uniq
        @prepared.other_statues.create!(shopify_product_id: id, title: title.to_s.squish.presence, basis: basis.to_s, skus: skus, decided_by: @by, created_at: Time.current)
        { "shop_product" => id, "basis" => basis.to_s, "skus" => skus }
      end
    end

    # Takes back that a product of the shop is another statue. Only while
    # this product has no link: once it is a product of the shop, its SKU
    # may carry the number the decision gave it, and taking the decision
    # back would hand it the other statue's SKU.
    def withdraw_other_statue(id)
      id = ShopProduct.gid(id)
      change("withdraw_other_statue") do
        other = @prepared.other_statues.find_by(shopify_product_id: id) or next nil
        if (link = @prepared.shop_product)
          raise Error, "The product is linked to #{link.shopify_product_id}: what was said about #{id} stays. Remove the link first, where that is possible."
        end

        other.destroy!
        { "shop_product" => id }
      end
    end

    # --- stock (docs/SHOPIFY.md, "Stock") ----------------------------------------

    # Units the owner bought for a variant of the shop. Until StoreMate is
    # connected a person records them here, or from a file
    # (Stock::PurchaseImport). A reference is recorded once per source:
    # the same purchase again changes nothing, the same reference with
    # other numbers is refused. One dated before the stock of the variant
    # was taken over is kept and does not count (ShopVariant#purchased).
    def record_purchase(shop_variant, quantity:, purchased_on:, reference: nil, source: "manual")
      raise Error, "Unknown source." unless %w[manual file].include?(source.to_s)

      quantity = whole(quantity, "A purchase is a whole number of units above 0.")
      raise Error, "A purchase is a whole number of units above 0." unless quantity.positive?

      date = day(purchased_on)
      raise Error, "A purchase is not dated in the future." if date > FeedSettings.business_day

      reference = reference.to_s.squish.truncate(100).presence
      change("record_purchase") do
        variant = own_variant!(shop_variant)
        same = reference && variant.purchases.standing.find_by(source: source.to_s, reference: reference)
        if same
          next nil if same.quantity == quantity && same.purchased_on == date

          raise Error, "#{reference} is recorded with #{same.quantity} units on #{same.purchased_on.iso8601}: void that purchase first."
        end

        purchase = variant.purchases.create!(quantity: quantity, purchased_on: date, reference: reference, source: source.to_s, entered_by: @by)
        { "purchase" => purchase.id, "shop_variant" => variant.shopify_variant_id, "quantity" => quantity, "purchased_on" => date.iso8601,
          "reference" => reference, "source" => source.to_s, "counted" => variant.counts_from?(date) }
      end
    end

    # Takes a purchase back that was recorded by mistake. It is kept, voided.
    def void_purchase(purchase)
      change("void_purchase") do
        purchase = own_variant!(purchase.shop_variant).purchases.find(purchase.id)
        next nil if purchase.voided?

        purchase.void!(by: @by)
        { "purchase" => purchase.id, "shop_variant" => purchase.shop_variant.shopify_variant_id, "quantity" => purchase.quantity, "source" => purchase.source }
      end
    end

    # Makes the stock of a product the shop had the import's (owner,
    # 2026-12-10): from now on the stock rule writes it. units: the units of
    # each variant the owner has ({ shop_variants.id => count }; 0 when all
    # that is on offer is offered for pre-order). seen: when the shop's
    # numbers the person looked at were read ({ shop_variants.id => time }).
    #
    # It rests on a reading of the shop a job made, not older than 30
    # minutes, and on exactly the reading the person saw: what the shop had
    # then counts as offered, the units as bought. Purchases dated before
    # tomorrow are in that number already and do not count again.
    def take_over_stock(units, seen:, now: Time.current)
      units = units.to_h.transform_keys(&:to_i)
      seen = seen.to_h.transform_keys(&:to_i)
      change("take_over_stock") do
        link = @prepared.shop_product or raise Error, "The product is not linked to a product of the shop."
        raise Error, "The import created this product: its stock is the import's from the start." if link.created?

        observed = link.shop_variants.reject(&:managed?)
        raise Error, "There is nothing to take over: no variant of the shop's product was paired, or every one is the import's already." if observed.empty?

        location = Shopify::References.new.stock_location&.shop_id or raise Error, "The shop has no single location for the stock: nothing is taken over."
        observed.each { |variant| check_reading!(variant, units, seen, location, now) }
        today = FeedSettings.business_day(now)
        taken = observed.map do |variant|
          own = whole(units[variant.id], "Say how many units the owner has of #{variant.sku || variant.shopify_variant_id}: a whole number, 0 or more.")
          variant.update!(managed_since: now, managed_by: @by, purchases_count_from: today + 1, location_id: location)
          variant.stock_entries.create!(
            reason: "take_over", quantity_before: nil, quantity_after: variant.shop_available, change: variant.shop_available, location_id: location,
            recorded_by: @by, details: { "read_at" => variant.shop_read_at.utc.iso8601(6) }, created_at: now
          )
          variant.purchases.create!(quantity: own, purchased_on: today, source: "take_over", entered_by: @by) if own.positive?
          { "shop_variant" => variant.shopify_variant_id, "shop_had" => variant.shop_available, "own_units" => own }
        end
        { "location" => location, "variants" => taken }
      end
    end

    # Says that the supplier's closed or gone listing is sold out: the
    # stock rule takes the offer to 0 (owner, 2026-12-08). Only for a listing
    # that is closed; one that delivers again needs no word.
    def declare_listing_sold_out
      change("declare_listing_sold_out") do
        # Said already, and still about this closing.
        next nil if @prepared.listing_sold_out_at && !Stock::Supply.word_spent?(@prepared)
        raise Error, "The supplier's listing is not closed: what it says counts." unless Stock::Supply.new.for(@prepared.active_variants).values.any?(&:closed?)

        earlier = @prepared.listing_sold_out_at
        @prepared.update!(listing_sold_out_at: Time.current, listing_sold_out_by: @by)
        { "listing" => "sold_out", "spent_word_of" => earlier&.utc&.iso8601 }.compact
      end
    end

    def withdraw_listing_sold_out
      change("withdraw_listing_sold_out") do
        next nil unless @prepared.listing_sold_out_at

        @prepared.update!(listing_sold_out_at: nil, listing_sold_out_by: nil)
        { "listing" => "sold_out", "was_by" => @prepared.listing_sold_out_by_before_last_save }
      end
    end

    # --- discounts (docs/SHOPIFY.md, "Discounts") -----------------------------------

    # A fixed amount in euros off the price of a variant of the shop (owner,
    # 2026-12-10). It stands beside the regular price and changes nothing of
    # the prepared product; the maintenance run alone writes it to the shop.
    # amount: a BigDecimal, an Integer, or a text such as "50" or "49,90".
    # ends_on: the last day it holds, or nothing.
    #
    # The variant's open discount is changed in place, and is wanted again
    # where a person had taken it back. Where the regular price is known
    # here, the amount is below it: the prepared price of a product the
    # import created, and the regular price a run recorded once it wrote
    # the discount. For a product the shop had that no run wrote yet, the
    # run checks it against the shop's price.
    def set_discount(shop_variant, amount:, ends_on: nil)
      amount = discount_amount(amount)
      last_day = ends_on.to_s.strip.empty? ? nil : day(ends_on)
      raise Error, "The last day of a discount is today or later." if last_day && last_day < FeedSettings.business_day

      change("set_discount") do
        variant = own_variant!(shop_variant)
        discount = variant.discounts.not_closed.first
        regular = discount&.written? ? discount.regular_price_eur : (variant.prepared_variant.price_eur if variant.shop_product.created?)
        if regular && amount >= regular
          raise Error, "#{variant.sku || variant.shopify_variant_id}: a discount of #{Shopify::ProductPlan.amount(amount)} is not below the regular price #{Shopify::ProductPlan.amount(regular)}."
        end
        next nil if discount && !discount.ended? && discount.amount_eur == amount && discount.ends_on == last_day

        before = discount && { "amount_before" => Shopify::ProductPlan.amount(discount.amount_eur), "ends_on_before" => discount.ends_on&.iso8601, "ended_before" => discount.ended_at&.utc&.iso8601 }
        if discount
          discount.update!(amount_eur: amount, ends_on: last_day, ended_at: nil, ended_by: nil)
        else
          discount = variant.discounts.create!(amount_eur: amount, ends_on: last_day, entered_by: @by)
        end
        { "discount" => discount.id, "shop_variant" => variant.shopify_variant_id, **before.to_h, "amount" => Shopify::ProductPlan.amount(amount), "ends_on" => last_day&.iso8601 }.compact
      end
    end

    # Takes a discount back. One no run wrote is closed at once: nothing of
    # it is in the shop. One a run wrote stays open until a maintenance run
    # put the regular price back.
    def end_discount(shop_variant)
      change("end_discount") do
        variant = own_variant!(shop_variant)
        discount = variant.discounts.not_closed.first or next nil
        next nil if discount.ended?

        now = Time.current
        discount.update!(ended_at: now, ended_by: @by, closed_at: (now unless discount.written?))
        { "discount" => discount.id, "shop_variant" => variant.shopify_variant_id, "amount" => Shopify::ProductPlan.amount(discount.amount_eur), "closed" => discount.closed? }
      end
    end

    private

    # Money is BigDecimal (rule 3): a Float is refused, a text is read as
    # the correction form reads a price.
    def discount_amount(value)
      raise ArgumentError, "a discount must be a BigDecimal, an Integer or a text, not #{value.class}" unless [ BigDecimal, Integer, String ].any? { |kind| value.is_a?(kind) }

      if value.is_a?(String)
        text = value.strip
        raise Error, "A discount is an amount in EUR such as 50 or 49,90." unless text.match?(CorrectionForm::PRICE)

        value = BigDecimal(text.tr(",", "."))
      end
      amount = BigDecimal(value)
      raise Error, "A discount is an amount in EUR above 0." unless amount.positive?
      raise Error, "A discount is an amount in EUR with at most two decimals." unless (amount * 100).frac.zero?

      amount
    end

    def own_variant!(shop_variant)
      raise ArgumentError, "does not belong to this prepared product" unless shop_variant.prepared_variant.prepared_product_id == @prepared.id

      shop_variant
    end

    # A person enters the shipping only where the price rules name none
    # (owner, 2026-12-11): from Pricing::Rules::MANUAL_FROM_USD on. Below
    # it a tier is the owner's rule, and an entry would never count.
    def check_shipping!(variant, amount)
      raise ArgumentError, "manual_shipping_cost_eur must be a BigDecimal, an Integer or nil, not #{amount.class}" unless amount.nil? || amount.is_a?(BigDecimal) || amount.is_a?(Integer)

      if variant.supplier_price_usd.nil?
        raise Error, "#{variant.name}: the supplier states no full price, so there is no cost a shipping cost could be part of."
      end
      unless variant.manual_shipping?
        raise Error, "#{variant.name}: #{variant.supplier_price_usd.to_s('F')} USD at the supplier, and for that the price rules name the shipping. " \
                     "A person enters the shipping cost only from #{Pricing::Rules::MANUAL_FROM_USD} USD on."
      end
      return if amount.nil?
      raise Error, "Shipping cost: an amount in EUR, 0 or more." if amount.negative?
      raise Error, "Shipping cost: an amount in EUR with at most two decimals." unless (amount.to_r * 100).denominator == 1
    end

    def check_reading!(variant, units, seen, location, now)
      name = variant.sku || variant.shopify_variant_id
      raise Error, "Say how many units the owner has of #{name}." unless units.key?(variant.id)
      raise Error, "The shop's stock of #{name} was not read: read it first." if variant.shop_available.nil? || variant.shop_read_at.nil?
      raise Error, "The shop's stock of #{name} was read at another location than the one the import keeps stock at: read it again." if variant.location_id != location
      if variant.shop_read_at < now - Shopify::Preview::MAX_AGE
        raise Error, "The shop's stock of #{name} was read more than #{Shopify::Preview::MAX_AGE.in_minutes.to_i} minutes ago: read it again."
      end
      return if seen[variant.id].to_s.present? && Time.iso8601(seen[variant.id].to_s).to_r == variant.shop_read_at.to_r

      raise Error, "The shop's stock of #{name} was read again after you looked: look at it again."
    rescue ArgumentError
      raise Error, "The shop's stock of #{name} was read again after you looked: look at it again."
    end

    def whole(value, message)
      return value if value.is_a?(Integer) && value >= 0
      raise Error, message unless value.to_s.strip.match?(/\A\d+\z/)

      value.to_s.strip.to_i
    end

    def day(value)
      return value if value.is_a?(Date)

      Date.iso8601(value.to_s.strip)
    rescue Date::Error
      raise Error, "#{value.to_s.inspect} is not a date (YYYY-MM-DD)."
    end

    def hold(kind, note)
      change(kind == "paused" ? "pause" : "exclude") do
        @prepared.update!(hold: kind, hold_note: note.to_s.squish.truncate(500).presence)
        { "note" => @prepared.hold_note }.compact
      end
    end

    # Runs the block under the product's lock and in one transaction. The
    # block returns what goes into the log, or nil when nothing changed.
    def change(action)
      Lock.with_prepared_product(@prepared) do |acquired|
        raise Busy, "The product is being prepared right now. Try again in a moment." unless acquired

        PreparedProduct.transaction do
          @prepared.reload
          details = yield
          next false if details.nil?

          @prepared.decisions.create!(action: action, decided_by: @by, details: details, created_at: Time.current)
          State.refresh!(@prepared)
          EventLog.info("import.decision", prepared_product: @prepared.id, action: action)
          true
        end
      end
    end

    # Only prepared fields can be corrected: nothing else of the row is
    # reachable from here, a state or a hold least of all.
    def differing(record, attributes)
      attributes = attributes.to_h.stringify_keys
      unknown = attributes.keys - record.class::PREPARED_FIELDS
      raise ArgumentError, "not a prepared field: #{unknown.join(', ')}" if unknown.any?

      changed = attributes.reject { |name, value| record.public_send(name) == value }
      # A companion is locked with its field, also when its value stays.
      COMPANIONS.each { |name, companion| changed[companion] = attributes[companion] if changed.key?(name) && attributes.key?(companion) }
      changed
    end

    def own!(record, collection)
      raise ArgumentError, "does not belong to this prepared product" unless collection.include?(record)

      record
    end
  end
end
