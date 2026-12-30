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

    # Why a product taken in for its stock is on hold, as its page says it.
    STOCK_ONLY_NOTE = "Taken in for its stock alone: the app prepares nothing and changes nothing else of it in the shop, but for \"Released in China\" once the goods are in stock and a discount you enter, both only after its stock is taken over.".freeze

    # What to do with such a product once its link was removed.
    STOCK_ONLY_UNLINKED = "This product was taken in for its stock only, and its link was removed. To take it in again, open \"Stock sync\", \"Take in for the stock\". " \
                          "To have the app prepare it like any other product, press \"Release\" in the menu \"More\"; then it can be linked here.".freeze

    # Why nothing is entered for a variant whose stock goes back to the shop.
    GIVING_BACK = "The stock of this variant is being given back to the shop, so this no longer counts. Wait until that is done; then you can take the stock over again.".freeze

    # What a join the import makes by itself may rest on (Successors::Verdict).
    AUTOMATIC_CARRIERS = %w[same_title identical_photos similar_photos model].freeze

    def initialize(prepared, by:)
      @prepared = prepared
      @by = by.to_s.presence or raise ArgumentError, "A decision needs a name."
    end

    # Sets fields of the product and locks them against later runs. Only
    # fields whose value differs are touched. Returns their names.
    def correct(attributes)
      raise Error, "Use the buttons at the image to choose its place." if attributes.to_h.stringify_keys.keys.intersect?(PLACES.values)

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
        raise Error, "No variant of the product holds #{unknown.map { |label| "\"#{label.truncate(PreparedVersionLine::LABEL_LIMIT)}\"" }.to_sentence}, so there is no line to write." if unknown.any?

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

    # A product the shop has (owner, 2026-12-23, #117: "the app shows the
    # finished text per product, and a person releases it"; docs/IMPORT.md,
    # "Products the shop has"): exactly the lines there are now may be added
    # to the description the shop has. shown: the digest of the lines the
    # page showed; others by now are not released. It writes the word down
    # and nothing else: only a push a person confirms sends the lines.
    def release_version_lines(shown:)
      change("release_version_lines") do
        release = VersionLineRelease.new(@prepared)
        raise Error, release.refusal if release.refusal
        raise Error, "The lines changed after the page was loaded. Look at them again, then release them." unless release.digest == shown.to_s
        next nil if release.holds?

        # What the creation sent counts for the first release: a person who
        # took it out since is asked for a second one before it is added again.
        first = @prepared.decisions.where(action: "release_version_lines").none? { |decision| decision.details.to_h["shop_product"] == @prepared.shop_product.shopify_product_id }
        done = first ? Shopify::ReleasedLines.sent_before(@prepared, release.lines) : {}
        @prepared.update_columns(version_lines_release: release.to_record(by: @by, at: Time.current, done: done), updated_at: Time.current)
        { "shop_product" => @prepared.shop_product.shopify_product_id, "lines" => release.lines }
      end
    end

    # Takes the release back. What a push added to the shop stays there, and
    # so does what the last reading found in the shop's text.
    def withdraw_version_lines
      change("withdraw_version_lines") do
        release = VersionLineRelease.new(@prepared)
        next nil unless release.released?

        @prepared.update_columns(version_lines_release: release.kept, updated_at: Time.current)
        {}
      end
    end

    # A person wants the photos of a product the shop has asked for what its
    # letters stand for: one question to a model, on the next run of the step
    # "version_lines", within the budgets. No product of the shop is asked
    # about without it.
    def ask_version_photos
      change("ask_version_photos") do
        next nil if @prepared.version_photos_asked_at
        raise Error, "The photos can be asked only for an open letter of a product the shop has, with approved photos that were not asked for it yet." unless Steps::ExplainVersions.askable?(@prepared)

        @prepared.update_columns(version_photos_asked_at: Time.current, updated_at: Time.current)
        # Due also where the same question could not be asked before.
        @prepared.steps.where(name: Steps::ExplainVersions.step_name).update_all(input_fingerprint: nil)
        {}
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
        raise Error, "The shop has this product already, so its images keep the order they have there." if @prepared.shop_product
        raise Error, "Only an approved image can get a place." unless image.approved? && image.sha256.present?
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
        raise Error, "This product is linked to #{link.shopify_product_id} already. Press \"Remove link\" first." if link
        # Without pairs its stock could never be taken over: they are made on that page.
        raise Error, STOCK_ONLY_UNLINKED if @prepared.stock_only?
        # Two decisions that contradict each other: neither is removed silently.
        raise Error, "You said #{id} is another statue. Press \"Take back\" first." if @prepared.other_statues.exists?(shopify_product_id: id)

        other = ShopProduct.find_by(shopify_product_id: id)
        raise Error, "Another product here (number #{other.prepared_product_id}) is linked to this product of the shop already." if other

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
        raise Error, "The app created this product in the shop, so the link stays." if link.created?
        # What the import knows of the variants' stock rests on the link.
        if link.shop_variants.any? { |variant| variant.managed? || variant.stock_entries.exists? || variant.purchases.exists? }
          raise Error, "The app keeps the stock of this product or kept it before, or purchases were entered for it, so the link stays."
        end
        # A discount rests on the variant it is for, and so does the price a run put back.
        raise Error, "A discount was entered for this product, so the link stays." if link.shop_variants.any? { |variant| variant.discounts.exists? }

        link.shop_variants.each(&:destroy!)
        link.shop_variants.reset
        link.destroy!
        @prepared.association(:shop_product).reset
        { "shop_product" => link.shopify_product_id }
      end
    end

    # Takes a product the shop had in for its stock alone (#51;
    # docs/SHOPIFY.md, "Taken in for the stock"): the hold "stock_only", which
    # keeps every run off it, a prepared variant for each variant of the
    # listing, the link, and which variant of the shop is which. In one
    # transaction, for a prepared product nothing was done for yet, or one
    # that is on this hold without a link. The stock stays the shop's until a
    # person takes it over (#take_over_stock); nothing is prepared, priced or
    # sent, and no model is asked.
    #
    # id, title: the shop's product. pairs: [{ id:, item:, sku:, key: }], a
    # variant of the shop as it was read just now and the variant_key of the
    # listing's variant a person confirmed for it (OlderProducts::Pairing
    # proposes only the certain ones).
    def take_in_for_stock(id, title:, pairs:)
      id = ShopProduct.gid(id)
      raise Error, "\"#{id}\" is not a product of the shop." unless id.match?(ShopProduct::ID)
      raise Error, "No variant of the shop was paired with one of the listing." if pairs.empty?
      raise Error, "A variant is in more than one pair." unless %i[id item key].all? { |name| pairs.map { |pair| pair[name] }.uniq.size == pairs.size }

      change("take_in_for_stock") do
        listing = stock_only_listing!
        raise Error, "This listing is linked to #{@prepared.shop_product.shopify_product_id} already." if @prepared.shop_product
        raise Error, "You said #{id} is another statue. Press \"Take back\" first." if @prepared.other_statues.exists?(shopify_product_id: id)

        other = ShopProduct.find_by(shopify_product_id: id)
        raise Error, "Another product here (number #{other.prepared_product_id}) is linked to this product of the shop already." if other
        if ShopVariant.where(shopify_variant_id: pairs.pluck(:id)).or(ShopVariant.where(inventory_item_id: pairs.pluck(:item))).exists?
          raise Error, "A variant of this product of the shop belongs to another product here."
        end

        @prepared.update!(hold: "stock_only", hold_note: STOCK_ONLY_NOTE)
        variants = stock_only_variants(listing)
        unknown = pairs.pluck(:key) - variants.keys
        raise Error, "The listing no longer has the variant #{unknown.first}." if unknown.any?

        link = @prepared.create_shop_product!(shopify_product_id: id, origin: "existing", basis: "manual", title: title.to_s.squish.presence, linked_by: @by)
        pairs.each { |pair| link.shop_variants.create!(prepared_variant: variants.fetch(pair[:key]), shopify_variant_id: pair[:id], inventory_item_id: pair[:item], sku: pair[:sku], basis: "paired") }
        { "shop_product" => id, "listing" => listing.id, "pairs" => pairs.to_h { |pair| [ pair[:id], pair[:key] ] } }
      end
    end

    # Says which variant of the listing a variant of the shop is, after the
    # supplier's row it was paired with is gone (OlderProducts::PairAgain).
    # Only for a product taken in for its stock: every other one is paired by
    # its preparation. Which prepared variant it is stays, and so does what
    # the import knows of its stock.
    def pair_again(shop_variant, key:)
      change("pair_again") do
        raise Error, "This product was not taken in for its stock alone: its preparation pairs its variants." unless @prepared.stock_only?

        again = OlderProducts::PairAgain.new(@prepared)
        raise Error, "This variant is paired with the listing already. Load the page again." unless again.lost.include?(shop_variant)
        listed = again.free.detect { |variant| variant.variant_key == key.to_s } or raise Error, "Choose a variant of the listing that is still free. Load the page again."

        variant = shop_variant.prepared_variant
        # One that stayed with an earlier listing at a join is this listing's from now on, until the pair is released (Successors::Join).
        variant.update!(variant_key: Successors::Join.tombstone(listed.product_id, variant.variant_key)) if again.left?(shop_variant)
        variant.sources.create!(product_variant: listed, role: "base")
        { "shop_variant" => shop_variant.shopify_variant_id, "listed" => listed.variant_key, "options" => listed.options }
      end
    end

    # Takes back which variant of the listing a variant of the shop is: a
    # wrong pair, or a label the supplier uses for another variant now. Only a
    # person does it, and only for a product taken in for its stock. The
    # variant is unpaired then until a person pairs it (#pair_again): code
    # never does again (OlderProducts::PairAgain#certain). One that had stayed
    # with an earlier listing at a join, before it was paired with this one,
    # follows that listing again (Successors::Join.released).
    def release_pair(shop_variant)
      change("release_pair") do
        raise Error, "This product was not taken in for its stock alone: its preparation pairs its variants." unless @prepared.stock_only?
        raise Error, "That variant does not belong to this product. Load the page again." unless shop_variant.shop_product_id == @prepared.shop_product&.id

        variant = shop_variant.prepared_variant
        source = variant.sources.find_by(role: "base") or raise Error, "This variant is not paired with the listing. Load the page again."
        listed = source.product_variant
        source.destroy!
        variant.update!(variant_key: Successors::Join.released(variant.variant_key, listed.product_id))
        { "shop_variant" => shop_variant.shopify_variant_id, "listed" => listed.variant_key, "options" => listed.options }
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
          raise Error, "#{id} is linked as this product, so it cannot be another statue. Press \"Remove link\" first."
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
          raise Error, "This product is linked to #{link.shopify_product_id}, so what you said about #{id} stays."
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

      quantity = whole(quantity, "Enter how many units you bought: a whole number, 1 or more.")
      raise Error, "Enter how many units you bought: a whole number, 1 or more." unless quantity.positive?

      date = day(purchased_on)
      raise Error, "The date of a purchase cannot be in the future." if date > FeedSettings.business_day

      reference = reference.to_s.squish.truncate(100).presence
      change("record_purchase") do
        variant = own_variant!(shop_variant)
        raise Error, GIVING_BACK if variant.giving_back?

        same = reference && variant.purchases.standing.find_by(source: source.to_s, reference: reference)
        if same
          next nil if same.quantity == quantity && same.purchased_on == date

          raise Error, "#{reference} is saved already, with #{same.quantity} units on #{same.purchased_on.iso8601}. Void that purchase first."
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
    # Where StoreMate names a variant (#107, #21), the log says
    # what it proposed beside what the person stated. It decides nothing.
    # export: a caller that takes over many has read it already.
    def take_over_stock(units, seen:, now: Time.current, export: Stock::Storemate::Holdings.current)
      units = units.to_h.transform_keys(&:to_i)
      seen = seen.to_h.transform_keys(&:to_i)
      change("take_over_stock") do
        link = @prepared.shop_product or raise Error, "This product is not linked to a product of the shop yet."
        raise Error, "The app created this product, so it keeps the stock already." if link.created?

        observed = link.shop_variants.reject(&:managed?)
        raise Error, "There is nothing to take over: the app keeps the stock of every variant already, or it knows none of the shop's variants." if observed.empty?

        location = Shopify::References.latest.stock_location&.shop_id or raise Error, "The app cannot tell at which location the stock is, so nothing was taken over. Check the locations in Shopify."
        observed.each { |variant| check_reading!(variant, units, seen, location, now) }
        today = FeedSettings.business_day(now)
        taken = observed.map do |variant|
          own = whole(units[variant.id], "Enter how many units of #{variant.sku || variant.shopify_variant_id} you have yourself: a whole number, 0 or more.")
          variant.update!(managed_since: now, managed_by: @by, purchases_count_from: today + 1, location_id: location, stock_sent: nil, stock_sent_at: nil)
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

    # Undoes a take-over (#51; docs/SHOPIFY.md, "Giving the stock back"), for
    # every variant of the product the import keeps: the units stated at the
    # take-over no longer count, no rule applies any more, and the shop gets
    # back what it had less what was sold since (Stock::Policy.put_back).
    # Where the import changed nothing (ShopVariant#as_taken_over?), the stock is the shop's at once;
    # otherwise the next maintenance run writes the number, a person's or the
    # scheduled run's within its limits, and the stock is the shop's then.
    #
    # Nothing is written here. The link, the pairs, the ledger and other
    # recorded purchases stay. Not for a product the import created: its
    # stock never was the shop's.
    def give_stock_back(now: Time.current)
      change("give_stock_back") do
        link = @prepared.shop_product or raise Error, "This product is not linked to a product of the shop yet."
        raise Error, "The app created this product, so its stock cannot be given back." if link.created?

        kept = link.shop_variants.select { |variant| variant.managed? && !variant.giving_back? }
        next nil if kept.empty?

        # On this hold a run writes a discount only while the app keeps the stock: nothing would put the regular price back.
        if @prepared.stock_only? && Discount.not_closed.exists?(shop_variant_id: kept.map(&:id))
          raise Error, "This product has a discount. End it first and wait until the regular price is back in the shop; then give the stock back."
        end

        given = kept.map do |variant|
          variant.lock!
          had = variant.had_at_take_over or raise Error, "The app does not know what the shop had of #{variant.sku || variant.shopify_variant_id} before, so it cannot give the stock back."
          changed = variant.offered - had
          at_once = variant.as_taken_over?
          variant.purchases.standing.where(source: "take_over").find_each { |purchase| purchase.void!(by: @by, now: now) }
          variant.update!(giving_back_since: now, giving_back_by: @by)
          back = variant.decision(nil).target
          variant.given_back! if at_once
          { "shop_variant" => variant.shopify_variant_id, "shop_had" => had, "changed_by_app" => changed, "puts_back" => (back unless at_once) }.compact
        end
        { "variants" => given }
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
      raise Error, "The last day of a discount must be today or later." if last_day && last_day < FeedSettings.business_day

      change("set_discount") do
        variant = own_variant!(shop_variant)
        raise Error, "This product was taken in for its stock only. Take its stock over first; then a discount can be entered." if @prepared.stock_only? && !variant.managed?
        raise Error, GIVING_BACK if @prepared.stock_only? && variant.giving_back?

        discount = variant.discounts.not_closed.first
        regular = discount&.known_regular || (variant.prepared_variant.price_eur if variant.shop_product.created?)
        if regular && amount >= regular
          raise Error, "#{variant.sku || variant.shopify_variant_id}: a discount of #{Shopify::ProductPlan.amount(amount)} EUR is too large, because the price is #{Shopify::ProductPlan.amount(regular)} EUR."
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

    # Takes a discount back. One no run wrote or sent is closed at once:
    # nothing of it is in the shop. One a run wrote, or sent without an
    # answer, stays open until a maintenance run put the regular price back,
    # or read that it never arrived. Where the shop no longer has the
    # product or the variant (Discount#out_of_shop?), no run can: it is
    # closed at once.
    def end_discount(shop_variant)
      change("end_discount") do
        variant = own_variant!(shop_variant)
        discount = variant.discounts.not_closed.first or next nil
        gone = discount.out_of_shop?
        next nil if discount.ended? && !gone

        now = Time.current
        closes = gone || !(discount.written? || discount.unanswered?)
        discount.update!((closes ? { closed_at: now, sent: nil, sent_at: nil } : {}).merge(discount.ended? ? {} : { ended_at: now, ended_by: @by }))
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
    # choices: for a product taken in for its stock (#170), whose variants
    # nobody prepared, a person says for each variant of the shop which one of
    # the new listing it is: { prepared variant's ID => the variant's key,
    # or Successors::TakenIn::STAYS }. The product stays on its hold: its
    # stock follows the new listing, and nothing is prepared.
    def join_successor(candidate, carried_by: "person", run_key: nil, choices: nil)
      automatic = @by == Successors::AUTOMATIC
      if automatic ? !AUTOMATIC_CARRIERS.include?(carried_by) : carried_by != "person"
        raise Error, automatic ? "A join by itself rests on the photos, the same title or the model's comparison." : "A person's join rests on their decision."
      end

      successor = side!(candidate)
      change_both("join_successor", successor) do
        candidate.reload
        raise Error, "This was decided already (#{candidate.status}). Load the page again." unless candidate.open?

        pairs = joinable!(candidate, successor, automatic: automatic, carried_by: carried_by, choices: choices)
        Successors::Join.new(@prepared, successor).join(candidate, pairs: pairs, carried_by: carried_by, by: @by, automatic: automatic, run_key: run_key)
      end
    end

    # A person says the new listing is not this product's successor. The
    # rule does not propose the pair again.
    def refuse_successor(candidate)
      successor = side!(candidate)
      change_both("refuse_successor", successor) do
        candidate.reload
        raise Error, "This was decided already (#{candidate.status}). Load the page again." unless candidate.open?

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
      raise Error, "Only a person can undo this." if @by == Successors::AUTOMATIC

      successor = side!(candidate)
      change_both("undo_join", successor, lapsing: true) do
        candidate.reload
        raise Error, "There is nothing to undo (#{candidate.status}). Load the page again." unless candidate.joined?

        log = @prepared.decisions.where(action: "join_successor").where("details->>'candidate' = ?", candidate.id.to_s).order(:id).last or
          raise Error, "The app no longer knows what this product was before, so it cannot be undone."
        unless @prepared.primary_source&.product_id == log.details["listing"]
          raise Error, "This product follows another listing by now, so it cannot be undone."
        end
        # The pairs a person confirmed then are of the new listing, and the undo would lay the old ones over them.
        if @prepared.decisions.where(action: "take_in_for_stock").where("id > ?", log.id).exists?
          raise Error, "This product was taken in again with the new listing since, so the join cannot be undone."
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
      raise Error, "Line #{label}: the English line changed in the meantime. Load the page again and check the #{name} line." if of != :any && row&.text != of
      raise Error, "Line #{label} (#{name}): there is no English line yet. Write that first." if text && row&.text.blank?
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
      raise Error, "This listing belongs to another product of the shop. To end that, press \"Undo\" on the page of that product." if @prepared.joined?
    end

    # What must hold, under both locks, for a join; returns the pairs of
    # variants, worked out again from the rows.
    def joinable!(candidate, successor, automatic:, carried_by:, choices:)
      raise Error, "The product of the shop is on hold. Release it first." unless Successors::Rule.old_side?(@prepared)
      raise Error, "This product is not in the shop, so no new listing can be joined to it." if @prepared.shop_product.nil?
      raise Error, "The new listing is in the shop as a product already. Put the two together in Shopify." if successor.shop_product
      raise Error, "The new listing was joined already." if successor.joined?
      if successor.other_statues.any? { |row| row.shopify_product_id == @prepared.shop_product.shopify_product_id }
        raise Error, "Somebody said that the two are different statues."
      end
      raise Error, "The new listing changed in the meantime. Load the page again." unless successor.supplier_product&.id == candidate.product_id
      raise Error, "This product follows another listing by now. Load the page again." unless @prepared.supplier_product&.id == candidate.former_product_id

      rule = Successors::Rule.new
      pairing = rule.pairing(@prepared, successor) or raise Error, "The variants of the two listings do not match: none has the same scale, edition and colour."
      return @prepared.stock_only? ? chosen_pairs(pairing, successor, choices) : pairing.pairs unless automatic

      raise Error, "The new listing is on hold. Release it first." if successor.held?

      candidates = rule.predecessors(successor)
      candidate_now = candidates.find { |found| found.product.id == @prepared.id }
      verdict = Successors::Verdict.call(
        candidates: candidates.size, successors: rule.successors(@prepared).size, complete: candidate_now&.complete? || false,
        evidence: Successors::Evidence.call(@prepared, successor), answer: candidate.answer,
        title: Successors::Titles.call(@prepared.supplier_product, successor.supplier_product), pre_order: candidate_now&.pre_order? || false,
        against: @prepared.stock_only? ? Successors::TakenIn.new(@prepared).against(successor.supplier_product) : []
      )
      raise Error, "The rule and the evidence no longer carry a join by itself (#{verdict.reasons.join(', ')})." unless candidate_now && verdict.join? && verdict.carrier == carried_by

      candidate_now.pairs
    end

    # The pairs a person chose for the shop's variants of a product taken in
    # for its stock, and the rule's for those the shop does not have.
    def chosen_pairs(pairing, successor, choices)
      choices = choices.to_h.to_h { |id, key| [ id.to_s, key.to_s ] }
      listed = successor.variants.reject(&:withdrawn?).index_by(&:variant_key)
      chosen = Successors::TakenIn.new(@prepared).in_shop.to_h { |read| [ read, choices[read.variant.id.to_s].to_s ] }
      raise Error, "Say for each variant of the shop which variant of the new listing it is, or that it is none of them." if chosen.empty? || chosen.value?("")

      chosen = chosen.reject { |_, key| key == Successors::TakenIn::STAYS }
      raise Error, "None of the shop's variants is one of the new listing, so there is nothing to join. If it is another statue, press \"Another statue\"." if chosen.empty?
      raise Error, "The new listing's variants changed in the meantime. Load the page again." unless (chosen.values - listed.keys).empty?
      raise Error, "You chose the same variant of the new listing twice. Each can be one variant of the shop only." unless chosen.values.uniq.size == chosen.size

      taken = chosen.values
      chosen.map { |read, key| Successors::Rule::Pair.new(old: read.variant, new: listed.fetch(key), read: read) } +
        pairing.pairs.reject { |pair| pair.old.shop_variant || taken.include?(pair.new.variant_key) }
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
        raise Error, "Enter the discount in EUR, for example 50 or 49,90." unless text.match?(CorrectionForm::PRICE)

        value = BigDecimal(text.tr(",", "."))
      end
      amount = BigDecimal(value)
      raise Error, "The discount must be more than 0 EUR." unless amount.positive?
      raise Error, "The discount can have two digits after the comma at most." unless (amount * 100).frac.zero?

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
        raise Error, "#{variant.name}: the supplier's full price is missing, so a shipping cost cannot be used."
      end
      unless variant.manual_shipping?
        raise Error, "#{variant.name}: #{variant.supplier_price_usd.to_s('F')} USD at the supplier. The app works out the shipping for this price by itself. " \
                     "You enter it only from #{Pricing::Rules::MANUAL_FROM_USD} USD on."
      end
      return if amount.nil?
      raise Error, "Enter the shipping cost in EUR, 0 or more." if amount.negative?
      raise Error, "The shipping cost can have two digits after the comma at most." unless (amount.to_r * 100).denominator == 1
    end

    # What StoreMate, by the source in force, proposed for the variant, for the log;
    # nil without one, or where it names no purchase of the variant.
    def proposed_by(export, variant)
      holding = export&.for(variant) or return
      { "upload" => export.upload.id, "source" => export.upload.source, "free" => holding.free, "unlinked_sales" => holding.unlinked_sales, "proposed" => holding.proposal }
    end

    def check_reading!(variant, units, seen, location, now)
      name = variant.sku || variant.shopify_variant_id
      raise Error, "Enter how many units of #{name} you have yourself." unless units.key?(variant.id)
      raise Error, "The shop's stock of #{name} is not known yet. Press \"Check stock and prices (dry run)\" first." if variant.shop_available.nil? || variant.shop_read_at.nil?
      raise Error, "The shop's stock of #{name} was read at another location. Press \"Check stock and prices (dry run)\" again." if variant.location_id != location
      if variant.shop_read_at < now - Shopify::Preview::MAX_AGE
        raise Error, "The shop's stock of #{name} was read more than #{Shopify::Preview::MAX_AGE.in_minutes.to_i} minutes ago. Press \"Check stock and prices (dry run)\" again."
      end
      return if seen[variant.id].to_s.present? && Time.iso8601(seen[variant.id].to_s).to_r == variant.shop_read_at.to_r

      raise Error, "The shop's stock of #{name} changed after you opened the page. Check the numbers again."
    rescue ArgumentError
      raise Error, "The shop's stock of #{name} changed after you opened the page. Check the numbers again."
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
      raise Error, "#{value.to_s.inspect} is not a date. Write it like 2026-05-31."
    end

    # The listing of a product that may be taken in for its stock: nothing
    # was prepared or decided for it, or it is on that hold already.
    def stock_only_listing!
      untouched = @prepared.hold.nil? && !@prepared.run_pending? && @prepared.steps.none? && @prepared.variants.none? && @prepared.decisions.none?
      raise Error, "The app prepares this listing for the shop already. Open its page and link the product of the shop there." unless @prepared.stock_only? || untouched

      listing = @prepared.supplier_product
      raise Error, "The supplier's listing is gone." if listing.nil? || listing.delisted?
      raise Error, "The page of the supplier's listing was not read yet." unless listing.published?

      listing
    end

    # { variant_key => the prepared variant }: one for each variant of the
    # listing, as the step "variants" makes them (Imports::Steps::ReadVariants),
    # without a price: nothing calculates one. One the listing no longer has
    # is withdrawn. The pairs of an earlier link go first: a variant may have
    # been paired with a row of another key since (#pair_again), and it has one
    # base alone.
    def stock_only_variants(listing)
      PreparedVariantSource.where(prepared_variant_id: @prepared.variants.reload.map(&:id), role: "base").destroy_all
      rows = @prepared.variants.reload.index_by(&:variant_key)
      made = listing.variants.reload.each_with_index.to_h do |listed, position|
        variant = rows[listed.variant_key] || @prepared.variants.build(variant_key: listed.variant_key)
        variant.assign_attributes(position: position, status: "active", status_reasons: [])
        variant.prepare("supplier", name: listed.name.presence || listed.variant_key, scale: listed.scale.presence, dimensions: listed.dimensions.presence)
        variant.save!
        variant.sources.create!(product_variant: listed, role: "base")
        [ listed.variant_key, variant ]
      end
      rows.except(*made.keys).each_value { |variant| variant.update!(status: "withdrawn", status_reasons: [ "not_listed" ]) unless variant.withdrawn? }
      made
    end

    def hold(kind, note)
      change(kind == "paused" ? "pause" : "exclude", lapsing: true) do
        not_joined!
        # Another hold would lose what this one says, and its release would prepare the product.
        raise Error, "This product was taken in for its stock alone, so nothing is prepared for it anyway. There is nothing to #{kind == 'paused' ? 'pause' : 'exclude'}." if @prepared.stock_only?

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
