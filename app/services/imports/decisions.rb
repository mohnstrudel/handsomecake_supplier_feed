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
  #
  # A pause, an exclusion, a link, an unlink and an undo end the open
  # successor proposals they take the ground from (#71; owner, 2026-12-14;
  # Successors::Lapse), in their transaction and under the locks of every
  # product of those proposals. No decision opens a proposal again: only the
  # step "successor" does, where the rule names the pair.
  class Decisions
    # Fields that are set together are handed back together.
    COMPANIONS = { "release_date" => "release_date_basis" }.freeze
    # The step that writes a field, for the fields another step than
    # "identity" (a product's) or "variants" (a variant's) writes.
    STEP_OF = {
      "franchise_id" => "franchise", "copy" => "copy", "translations" => "translation", "sku" => "identity", "price_eur" => "pricing",
      "manual_shipping_cost_eur" => "pricing", "edition" => "variant_values", "color" => "variant_values", "name" => "variant_values",
      "first_image_sha256" => "image_order", "second_image_sha256" => "image_order"
    }.freeze
    # The two places of the shop's order a person sets with the buttons of
    # an image (#place_image), never with a correction.
    PLACES = { "first" => "first_image_sha256", "second" => "second_image_sha256" }.freeze

    # What the log says where a product has no standing of its own (#121).
    AS_FRANCHISE = "as its franchise".freeze

    # What a join the import makes by itself may rest on (Successors::Verdict).
    AUTOMATIC_CARRIERS = %w[same_title identical_photos similar_photos model].freeze

    def initialize(prepared, by:)
      @prepared = prepared
      @by = by.to_s.presence or raise ArgumentError, "A decision needs a name."
    end

    # Sets fields of the product and locks them against later runs. Only
    # fields whose value differs are touched. Returns their names.
    def correct(attributes)
      raise Error, "An image is placed with its buttons." if attributes.to_h.stringify_keys.keys.intersect?(PLACES.values)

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

    # Says what labels of the product's variants stand for in the
    # description (owner, 2026-12-23, #117; docs/IMPORT.md, "What the
    # letters stand for"), and locks each line that changes, alone: the
    # step "version_lines" leaves it as it is, and the description's own
    # lock plays no part. texts: { label => text }, an empty text for no
    # line. Only labels a variant holds, a text of at most
    # PreparedVersionLine::LIMIT characters, and only lines are touched
    # whose text differs, or whose label is on other variants than when a
    # person wrote the line (the same text given again confirms it). Each
    # keeps the variants its label is on. Returns nothing where none is.
    #
    # translations: { language => { label => text } }, the line in another
    # language, locked alone too. It keeps the English line it is of (the
    # one of the same form, where that changes too); an empty text gives the
    # line in that language the English words. of: { label => text }, the
    # English lines the translations were written for: where one is another
    # by now, nothing is saved.
    def correct_version_lines(texts, translations = {}, of = {})
      texts = line_texts(texts)
      translations = translations.to_h.to_h { |language, own| [ language.to_s, line_texts(own) ] }
      change("correct_version_lines") do
        variants = @prepared.active_variants.to_a
        unknown = (texts.keys + translations.values.flat_map(&:keys)).uniq - VersionLines.labels(variants.map(&:edition))
        raise Error, "No variant of the product holds #{unknown.map { |label| "\"#{label.truncate(PreparedVersionLine::LABEL_LIMIT)}\"" }.to_sentence}: there is no line to write." if unknown.any?

        changed = texts.filter_map do |label, text|
          if text && text.size > PreparedVersionLine::LIMIT
            raise Error, "Line #{label}: at most #{PreparedVersionLine::LIMIT} characters (it has #{text.size})."
          end

          row = @prepared.version_lines.find_or_initialize_by(label: label)
          # A line given again as it is counts where its label moved to
          # other variants since: the person says it still fits.
          next if row.text == text && !VersionLines.outdated?(row, variants)

          row.correct("text" => text)
          # What the label stood for when the line was written: the variants it was on.
          row.details = row.details.to_h.merge("held_by" => VersionLines.holders(variants, label))
          row.save!
          label
        end
        translated = translations.flat_map { |language, own| own.filter_map { |label, text| [ label, language ] if correct_translation(language, label, text, of: of.fetch(label, :any)) } }
        changed.empty? && translated.empty? ? nil : { "labels" => changed, "translations" => translated.map { |label, language| "#{label} (#{language})" }.presence }.compact
      end
    end

    # Hands a line back to the preparation: the step "version_lines" writes
    # it again from the supplier's words on its next run. Its text stays
    # until then, but for a line whose label is on other variants than when
    # the person wrote it: unlocked, nothing would keep those words from
    # being sent for the wrong version, so they go with the lock.
    #
    # language: hands back the line in that language alone. Its words go with
    # the lock, and the step "translation" writes it again where the line is
    # one it translates; until then, and for a name, the English one stands.
    def unlock_version_line(label, language: nil)
      change("unlock_version_line") do
        row = @prepared.version_lines.find_by(label: label.to_s)
        next unlock_translation(row, language.to_s) if language
        next nil unless row&.locked?("text")

        outdated = VersionLines.outdated?(row, @prepared.active_variants.to_a)
        row.unlock("text")
        row.prepare("derived", text: nil) if outdated
        row.save!
        # The step has to write the line again, also when its input is what
        # it was before the person's line (no run came in between).
        @prepared.steps.where(name: Steps::ExplainVersions.step_name).update_all(input_fingerprint: nil)
        { "label" => row.label }
      end
    end

    # decision: "approved", "excluded" or nil to take a decision back.
    #
    # The decision is about the reviewed file. An image that was held back
    # was not looked at while its file changed (Ai::Tasks::ReviewGallery):
    # where nothing says that the file is still the reviewed one, an image
    # that becomes approved is due for the content review again, which
    # judges the file that is there now. Nothing is created until then
    # (Imports::Pipeline#due_for_creation).
    def decide_image(image, decision)
      own!(image, @prepared.images)
      raise Error, (decision == "approved" && image.approval_refusal) || "Unknown decision." unless image.decision_allowed?(decision)

      change("image_decision") do
        next nil if image.decision == decision

        image.decide(decision, by: @by).save!
        freed = free_place(image)
        again = image.approved? && !Images::ReviewedFile.unchanged?(image, image.product_image)
        @prepared.steps.where(name: Steps::ReviewImages.step_name).update_all(input_fingerprint: nil) if again
        { "image" => image.product_image_id, "sha256" => image.sha256, "decision" => decision || "withdrawn", "reviewed" => image.reviewed_status, "freed" => freed, "review_again" => (true if again) }.compact
      end
    end

    # Sets the first or the second image of a new product in the shop
    # (owner, 2026-12-15, #80; docs/IMPORT.md, "The image order") and locks
    # that place: the step "image_order" keeps it and chooses the other
    # around it. Only an approved image, and never for a product the shop
    # has: its images keep the order they have there. Where the other place
    # holds the same image, it is freed: the newer word wins.
    def place_image(image, place)
      own!(image, @prepared.images)
      field = PLACES.fetch(place.to_s) { raise Error, "Unknown place." }

      change("place_image") do
        image.reload
        raise Error, "The shop has this product: its images keep the order they have there." if @prepared.shop_product
        raise Error, "Only an approved image can be placed." unless image.approved? && image.sha256.present?
        next nil if @prepared.public_send(field) == image.sha256 && @prepared.locked?(field)

        other = (PLACES.values - [ field ]).sole
        freed = (PLACES.key(other) if @prepared.public_send(other) == image.sha256)
        release_place(other) if freed
        @prepared.correct(field => image.sha256)
        @prepared.save!
        # The step chooses the other place again, also where its input is
        # what it was before.
        @prepared.steps.where(name: STEP_OF.fetch(field)).update_all(input_fingerprint: nil)
        { "image" => image.product_image_id, "sha256" => image.sha256, "place" => place.to_s, "freed" => freed }.compact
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

    # A pause or an exclusion of either listing of an open successor
    # proposal ends it (owner, 2026-12-14): the proposal lapses and holds
    # the stock no longer.
    def pause(note = nil) = hold("paused", note)
    def exclude(note = nil) = hold("excluded", note)

    # Ends a pause or a person's exclusion. A joined product is released by
    # the undo on the product it went into, and only so. It opens no
    # successor proposal that lapsed: the step "successor" of the new
    # listing is due, and its next run proposes the pair again where the
    # rule still names it (owner, 2026-12-14).
    def release
      change("release") do
        not_joined!
        next nil unless @prepared.held?

        was = @prepared.hold
        @prepared.update!(hold: nil, hold_note: nil)
        { "was" => was }
      end
    end

    # Sets the product apart from its franchise (#121): "main" or "side",
    # or nil for "as its franchise" again. A person's word alone: no step
    # writes it, it is no prepared field and has no lock, like a hold. It is
    # in no step's input and is never sent to the shop; Imports::Standing
    # reads it. Returns whether anything changed.
    def set_standing(standing)
      standing = standing.to_s.strip.presence
      raise Error, "Choose \"as its franchise\", main or side." unless standing.nil? || Standing::VALUES.include?(standing)

      change("set_standing") do
        was = @prepared.standing
        next nil if was == standing

        @prepared.update!(standing: standing)
        { "standing" => standing || AS_FRANCHISE, "was" => was || AS_FRANCHISE }
      end
    end

    # Says which product of the shop this one is. From then on the import
    # completes that product and creates no second one. id: the product's
    # number or gid; basis: how it was recognised (ShopProduct::BASES). A
    # new listing that becomes a product of the shop is no successor of
    # another one: its open proposals lapse.
    def link_shop_product(id, title: nil, basis: "manual")
      id = ShopProduct.gid(id)
      raise Error, "\"#{id}\" is not a product of the shop." unless id.match?(ShopProduct::ID)
      raise Error, "Unknown basis." unless ShopProduct::BASES.include?(basis.to_s)

      change("link_shop_product", lapsing: true) do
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
    # A product that is no product of the shop takes no successor: its open
    # proposals lapse.
    def unlink_shop_product
      change("unlink_shop_product", lapsing: true) do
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
    #
    # Where StoreMate's export in use names a variant (#107), the log says
    # what it proposed beside what the person stated. It decides nothing.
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
        export = Stock::Storemate::Holdings.current
        taken = observed.map do |variant|
          own = whole(units[variant.id], "Say how many units the owner has of #{variant.sku || variant.shopify_variant_id}: a whole number, 0 or more.")
          variant.update!(managed_since: now, managed_by: @by, purchases_count_from: today + 1, location_id: location)
          variant.stock_entries.create!(
            reason: "take_over", quantity_before: nil, quantity_after: variant.shop_available, change: variant.shop_available, location_id: location,
            recorded_by: @by, details: { "read_at" => variant.shop_read_at.utc.iso8601(6) }, created_at: now
          )
          variant.purchases.create!(quantity: own, purchased_on: today, source: "take_over", entered_by: @by) if own.positive?
          { "shop_variant" => variant.shopify_variant_id, "shop_had" => variant.shop_available, "own_units" => own, "export" => proposed_by(export, variant) }.compact
        end
        { "location" => location, "variants" => taken }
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

    # The new listing of a successor candidate becomes the listing this
    # product of the shop reads (docs/IMPORT.md, "A successor listing";
    # Successors::Join says what changes). carried_by: what the join rests
    # on; a person's join rests on their decision ("person"), a join the
    # import makes by itself (by: Successors::AUTOMATIC) on one of the four
    # kinds of evidence, checked again here: the rule, the titles, the
    # photos and the model's answer as they are now must still carry it.
    def join_successor(candidate, carried_by: "person", run_key: nil)
      automatic = @by == Successors::AUTOMATIC
      if automatic ? !AUTOMATIC_CARRIERS.include?(carried_by) : carried_by != "person"
        raise Error, automatic ? "A join by itself rests on the photos, the same title or the model's comparison." : "A person's join rests on their decision."
      end

      successor = side!(candidate)
      change_both("join_successor", successor) do
        candidate.reload
        raise Error, "The proposal is #{candidate.status} already." unless candidate.open?

        pairs = joinable!(candidate, successor, automatic: automatic, carried_by: carried_by)
        Successors::Join.new(@prepared, successor).join(candidate, pairs: pairs, carried_by: carried_by, by: @by, automatic: automatic, run_key: run_key)
      end
    end

    # A person says the new listing is not this product's successor. The
    # rule does not propose the pair again.
    def refuse_successor(candidate)
      successor = side!(candidate)
      change_both("refuse_successor", successor) do
        candidate.reload
        raise Error, "The proposal is #{candidate.status} already." unless candidate.open?

        candidate.update!(status: "refused", decided_by: @by, decided_at: Time.current)
        shared = { "candidate" => candidate.id, "listing" => candidate.product_id, "former_listing" => candidate.former_product_id }.compact
        [ shared.merge("successor" => successor.id), shared.merge("product" => @prepared.id) ]
      end
    end

    # Takes a join back, a person's decision only: the new listing becomes
    # the listing of its own prepared product again, and the pair is refused.
    # What a maintenance run wrote meanwhile stays. A proposal opened for
    # the product since the join names the listing it no longer reads: it
    # lapses.
    def undo_join(candidate)
      raise Error, "Only a person undoes a join." if @by == Successors::AUTOMATIC

      successor = side!(candidate)
      change_both("undo_join", successor, lapsing: true) do
        candidate.reload
        raise Error, "The proposal is #{candidate.status}, not joined." unless candidate.joined?

        log = @prepared.decisions.where(action: "join_successor").where("details->>'candidate' = ?", candidate.id.to_s).order(:id).last or
          raise Error, "The join is not in the log of this product."
        unless @prepared.primary_source&.product_id == log.details["listing"]
          raise Error, "The product reads another listing than the one it was joined with; the join cannot be undone."
        end

        Successors::Join.new(@prepared, successor).undo(candidate, log, by: @by)
      end
    end

    private

    def line_texts(texts) = texts.to_h.to_h { |label, text| [ label.to_s, text.to_s.squish.presence ] }

    # Sets one line in one language and locks it. Whether it changed: a
    # text given again as it is counts where the English line is another
    # than it was written for.
    def correct_translation(language, label, text, of:)
      name = PreparedVersionLine::LANGUAGES.fetch(language) { raise Error, "Unknown language." }
      raise Error, "Line #{label} (#{name}): at most #{PreparedVersionLine::LIMIT} characters (it has #{text.size})." if text && text.size > PreparedVersionLine::LIMIT

      row = @prepared.version_lines.find_by(label: label)
      return false if row.nil? && text.nil?
      raise Error, "Line #{label}: the English line changed meanwhile. Load the page again and check the #{name} one." if of != :any && row&.text != of
      raise Error, "Line #{label} (#{name}): there is no English line it could be the translation of. Write that first." if text && row&.text.blank?
      return false if row.translation(language) == text && !row.translation_outdated?(language)

      row.correct(PreparedVersionLine.field_of(language) => row.translated(text))
      row.save!
    end

    def unlock_translation(row, language)
      return nil unless row && PreparedVersionLine::LANGUAGES.key?(language) && row.locked?(PreparedVersionLine.field_of(language))

      row.unlock(PreparedVersionLine.field_of(language))
      row.prepare("model", PreparedVersionLine.field_of(language) => nil)
      row.save!
      translate_again(row.label)
      { "label" => row.label, "language" => language }
    end

    # The step "translation" writes a line that was handed back again, also
    # when its input is what it was; its answer is in the cache. Not a line
    # it did not ask about, and none of a product of the shop, for which it
    # asks about no line.
    def translate_again(label)
      record = @prepared.steps.find_by(name: Steps::TranslateDescription.step_name)
      record.update!(input_fingerprint: nil) if record && @prepared.shop_product.nil? && record.details["lines"].to_a.include?(label)
    end

    # The other side of a successor candidate of this product of the shop.
    def side!(candidate)
      raise ArgumentError, "the candidate is not one of this product's" unless candidate.prepared_product_id == @prepared.id

      candidate.successor
    end

    def not_joined!
      raise Error, "The product was joined into another product of the shop; only the undo on that product ends it." if @prepared.joined?
    end

    # What must hold, under both locks, for a join; returns the pairs of
    # variants, worked out again from the rows.
    def joinable!(candidate, successor, automatic:, carried_by:)
      raise Error, "The product of the shop is on hold. Release it first." if @prepared.held?
      raise Error, "This product is not in the shop: only a product of the shop takes a successor." if @prepared.shop_product.nil?
      raise Error, "The new listing's product is in the shop itself: two products of the shop are a person's work there." if successor.shop_product
      raise Error, "The new listing was joined already." if successor.joined?
      if successor.other_statues.any? { |row| row.shopify_product_id == @prepared.shop_product.shopify_product_id }
        raise Error, "A person said the product of the shop is another statue than the new listing."
      end
      raise Error, "The new listing is no longer the one proposed." unless successor.supplier_product&.id == candidate.product_id
      raise Error, "The product reads another listing than the one proposed." unless @prepared.supplier_product&.id == candidate.former_product_id

      rule = Successors::Rule.new
      pairing = rule.pairing(@prepared, successor) or raise Error, "No variant of the new listing pairs with one of the product's."
      return pairing.pairs unless automatic

      raise Error, "The new listing's product is on hold." if successor.held?

      candidates = rule.predecessors(successor)
      candidate_now = candidates.find { |found| found.product.id == @prepared.id }
      verdict = Successors::Verdict.call(
        candidates: candidates.size, successors: rule.successors(@prepared).size, complete: candidate_now&.complete? || false,
        evidence: Successors::Evidence.call(@prepared, successor), answer: candidate.answer,
        title: Successors::Titles.call(@prepared.supplier_product, successor.supplier_product), pre_order: candidate_now&.pre_order? || false
      )
      raise Error, "The rule and the evidence no longer carry a join by itself (#{verdict.reasons.join(', ')})." unless candidate_now && verdict.join? && verdict.carrier == carried_by

      candidate_now.pairs
    end

    # Like #change, for a decision about two prepared products: under the
    # locks of both (this product's first), in one transaction, with a log
    # entry on each (the same action) and both states worked out again. The
    # block returns the details of the two entries, this product's first.
    # lapsing: as for #change, for the proposals of both products.
    def change_both(action, other, lapsing: false)
      products = [ @prepared, other ]
      locked(products + (lapsing ? partners(products) : [])) do |held|
        PreparedProduct.transaction do
          @prepared.reload
          other.reload
          mine, theirs = yield
          lapsed = lapsing ? lapse!(SuccessorCandidate.where(prepared_product_id: products.map(&:id)).or(SuccessorCandidate.where(successor_id: products.map(&:id))), action, held) : []
          mine, theirs = [ mine, theirs ].map { |details| lapsed.any? ? details.merge("lapsed" => lapsed.map(&:id)) : details }
          now = Time.current
          @prepared.decisions.create!(action: action, decided_by: @by, details: mine, created_at: now)
          other.decisions.create!(action: action, decided_by: @by, details: theirs, created_at: now)
          State.refresh!(@prepared.reload)
          State.refresh!(other.reload)
          EventLog.info("import.decision", prepared_product: @prepared.id, action: action, other: other.id)
          EventLog.info("import.decision", prepared_product: other.id, action: action, other: @prepared.id)
          true
        end
      end
    end

    # Takes the try-locks of the products in their order and yields the
    # products. One that is not free raises Busy, and nothing is changed:
    # a lock is never waited for, so no order of two decisions can deadlock.
    def locked(products, index = 0, &block)
      return block.call(products) if index == products.size

      Lock.with_prepared_product(products[index]) do |acquired|
        unless acquired
          raise Busy, index.zero? ? "The product is being prepared right now. Try again in a moment." : "The other product is being prepared right now. Try again in a moment."
        end

        locked(products, index + 1, &block)
      end
    end

    # The other sides of the open successor proposals of the products, in
    # ascending ID: the products a lapse would log on and make due.
    def partners(products)
      ids = products.map(&:id)
      rows = SuccessorCandidate.open.where(prepared_product_id: ids).or(SuccessorCandidate.open.where(successor_id: ids))
      others = rows.pluck(:prepared_product_id, :successor_id).flatten.uniq - ids
      PreparedProduct.where(id: others).order(:id).to_a
    end

    # Lapses the open proposals among rows that no longer stand
    # (Successors::Lapse). A proposal that would lapse and has a product
    # that is not locked was opened since the partners were read: Busy, and
    # the transaction changes nothing.
    def lapse!(rows, action, held)
      ids = held.map(&:id)
      opened = rows.where(status: "open").where.not(prepared_product_id: ids).or(rows.where(status: "open").where.not(successor_id: ids))
      raise Busy, "The other product is being prepared right now. Try again in a moment." if opened.any? { |row| Successors::Lapse.reason(row) }

      Successors::Lapse.call(rows, by: @by, cause: action)
    end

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

    # What StoreMate's export in use proposed for the variant, for the log;
    # nil without one, or where it names no purchase of the variant.
    def proposed_by(export, variant)
      holding = export&.for(variant) or return
      { "upload" => export.upload.id, "free" => holding.free, "unlinked_sales" => holding.unlinked_sales, "proposed" => holding.proposal }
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
      change(kind == "paused" ? "pause" : "exclude", lapsing: true) do
        not_joined!
        @prepared.update!(hold: kind, hold_note: note.to_s.squish.truncate(500).presence)
        { "note" => @prepared.hold_note }.compact
      end
    end

    # Runs the block under the product's lock and in one transaction. The
    # block returns what goes into the log, or nil when nothing changed.
    # lapsing: the decision may take the ground from open successor
    # proposals of the product. Their other products are locked too, after
    # this one, in ascending ID, and a proposal that no longer stands lapses
    # in the same transaction; its candidate goes into the log entry. Without
    # an open proposal only this product is locked, as for every decision.
    def change(action, lapsing: false)
      locked([ @prepared, *(lapsing ? partners([ @prepared ]) : []) ]) do |held|
        PreparedProduct.transaction do
          @prepared.reload
          details = yield
          next false if details.nil?

          lapsed = lapsing ? lapse!(SuccessorCandidate.of(@prepared), action, held) : []
          details = details.merge("lapsed" => lapsed.map(&:id)) if lapsed.any?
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

    # An image that is no longer approved gives up the place it holds, also
    # one a person set: the place is emptied and handed back, and the next
    # run chooses again among the photos that are left. A copy of the same
    # file that stays approved keeps it. Returns the place freed, or nil.
    def free_place(image)
      return nil if image.approved? || image.sha256.blank?
      return nil if @prepared.images.reload.any? { |other| other.id != image.id && other.approved? && other.sha256 == image.sha256 }

      field = PLACES.values.find { |name| @prepared.public_send(name) == image.sha256 } or return nil
      release_place(field)
      @prepared.save!
      # The step's record no longer says what the product has: it chooses
      # again, also where its input is back to what it was (the decision
      # taken back before a run), and no wait brings the record back as it
      # was (Imports::Pipeline, a record that only waited).
      @prepared.steps.where(name: STEP_OF.fetch(field)).update_all(input_fingerprint: nil)
      PLACES.key(field)
    end

    # Through PreparedFields: unlocked, then emptied as the step would.
    def release_place(field)
      @prepared.unlock(field)
      @prepared.prepare("model", field => nil)
    end

    def own!(record, collection)
      raise ArgumentError, "does not belong to this prepared product" unless collection.include?(record)

      record
    end
  end
end
