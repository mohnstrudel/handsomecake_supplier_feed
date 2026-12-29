module Imports
  module Successors
    # Which new listing may be the successor of which product of the shop
    # (owner, 2026-12-13; docs/IMPORT.md, "A successor listing"). It reads the
    # database, asks nobody and changes nothing; no model finds a candidate.
    #
    # A pair is a candidate when all of this holds:
    # * new side: no hold, no product of the shop; its listing is extracted,
    #   not delisted, in stock, and states a studio and a character; at least
    #   one active variant;
    # * old side: another prepared product with a product of the shop and no
    #   hold, or taken in for its stock alone (hold "stock_only"; owner,
    #   2026-12-29, #170; TakenIn says what stands in for what nobody
    #   prepared), whose primary listing is another listing of the same supplier
    #   and closed (#closing): a pre-order that closed (CLOSED, or delisted),
    #   or a listing that is gone (delisted) or shown as discontinued,
    #   whatever it was before (owner, 2026-12-13, decision 5 of #51; #68).
    #   A listing that is only sold out counts only where it was a
    #   pre-order: the supplier refills it under its own URL. A pre-order:
    #   its title says so (WarehouseLocation::PREORDER_TITLE), or the last
    #   availability the feed recorded for it before it closed was
    #   "preorder" (product_changes);
    # * the studio of the new listing is the product's or its listing's
    #   (Names.studio_key: without words like "Studio" and without spaces),
    #   and so is the character (Names.same_person?: its words in any order,
    #   or its letters without spaces; owner, 2026-12-13, on #68);
    # * at least one pair of variants: a variant of the product (active, or
    #   one the shop has) and an active variant of the new listing with the
    #   same scale, edition and colour, one to one. Of a product taken in
    #   for its stock code reads them in the supplier's words alone; where it
    #   cannot tell them the pair is a candidate for a person, without a pair
    #   of variants (TakenIn#open_to?);
    # * no word against it: no refusal of the pair, and no word of a person
    #   that the product of the shop is another statue (other_statues).
    #
    # complete, what "the rule's fields agree" means for a join by itself:
    # every such variant of the product and every active variant of the new
    # listing is in exactly one pair, and every pair states a scale and an
    # edition. A missing scale or edition is never taken as agreeing.
    class Rule
      CLOSED = %w[discontinued out_of_stock].freeze
      # What a listing showed that says nothing about what it was before it closed.
      SILENT = (CLOSED + %w[unknown]).freeze
      # The holds a product of the shop may be on as an old side.
      OLD_HOLDS = [ nil, "stock_only" ].freeze
      PRELOAD = [ :shop_product, :other_statues, :images, { variants: :shop_variant }, :supplier_product ].freeze

      # How the old listing is known: "pre_order" (pre_order: "title" or
      # "recorded"), else "gone" or "discontinued" (pre_order: nil). A
      # pre-order stays a pre-order also where it is gone.
      Closing = Data.define(:known_as, :pre_order)

      # old: the variant of the product of the shop; new: the new listing's.
      # read: what the old one says, where nobody prepared it (TakenIn::Read).
      Pair = Data.define(:old, :new, :read) do
        def initialize(old:, new:, read: nil) = super

        # A letter code gave in the supplier's order (Imports::VariantProposal)
        # means nothing across two listings: such a pair is a person's. So
        # is a tier with such a letter ("Regular A", "Exclusive B"; #116).
        def stated? = [ (read || old).scale, (read || old).edition, new.scale, new.edition ].all?(&:present?) && [ *(old unless read), new ].none? { |variant| Rule.lettered?(variant) }

        def to_h
          { "old" => old.id, "new" => new.id, "old_key" => old.variant_key, "new_key" => new.variant_key, "scale" => new.scale, "edition" => new.edition, "color" => new.color }
        end
      end

      # product: the prepared product of the shop; listing: its primary
      # listing, the one that closed; successor: the prepared product of the
      # new listing; new_listing: its listing; known_as and pre_order: how
      # the old listing is known (Closing).
      Candidate = Data.define(:product, :listing, :successor, :new_listing, :pairs, :unpaired, :complete, :pre_order, :known_as) do
        def complete? = complete
        def pre_order? = known_as == "pre_order"

        # What the rule matched (successor_candidates.basis).
        def basis
          {
            "studio" => new_listing.studio, "character" => new_listing.character,
            "product" => { "id" => product.id, "title" => Successors.title_of(product), "studio" => product.studio, "character" => product.character },
            "former_listing" => listing_basis(listing).merge("pre_order" => pre_order, "known_as" => known_as),
            "listing" => listing_basis(new_listing),
            "pairs" => pairs.map(&:to_h), "unpaired" => unpaired, "complete" => complete
          }
        end

        private

        def listing_basis(listing)
          { "id" => listing.id, "title" => listing.original_title, "availability" => listing.availability, "delisted" => listing.delisted? }
        end
      end

      # A letter code gave: in the supplier's order, or after a tier.
      def self.letter_given?(edition, origin) = origin == "derived" && (edition.to_s.match?(VariantProposal::LETTER) || VariantPair.letter_of(edition).present?)
      def self.lettered?(variant) = letter_given?(variant.edition, variant.origin_of("edition"))

      # Whether a prepared product's hold lets it be an old side.
      def self.old_side?(prepared) = OLD_HOLDS.include?(prepared.hold)

      def self.predecessors(prepared) = new.predecessors(prepared)
      def self.successors(prepared) = new.successors(prepared)

      # Whether the prepared product can be the new side of a pair at all,
      # from what is loaded: no query where its listing and its product of
      # the shop are loaded (Automation::Selection::PRELOAD).
      def self.new_side?(prepared)
        listing = prepared.supplier_product
        return false if prepared.held? || listing.nil? || prepared.shop_product.present?

        listing.published? && !listing.delisted? && listing.availability == "in_stock" &&
          Names.slug(listing.studio).present? && Names.person_key(listing.character).present?
      end

      # The candidates for the prepared product of a new listing: products
      # of the shop whose closed listing it may succeed.
      def predecessors(prepared)
        return [] unless self.class.new_side?(prepared) && prepared.variants.any?(&:active?)

        listing = prepared.supplier_product
        refused = SuccessorCandidate.where(successor_id: prepared.id, status: "refused").pluck(:prepared_product_id)
        ids = old_side_rows(listing).filter_map { |id, studios, characters| id if names_agree?(listing.studio, listing.character, studios, characters) }
        ids -= refused + [ prepared.id ]
        return [] if ids.empty?

        PreparedProduct.where(id: ids).includes(*PRELOAD).order(:id).filter_map do |old|
          closing = closing(old.supplier_product)
          pairing(old, prepared, closing) if closing && !other_statue?(prepared, old)
        end
      end

      # The new listings that are candidates for a product of the shop.
      def successors(prepared)
        listing = prepared.supplier_product
        return [] if !self.class.old_side?(prepared) || listing.nil? || prepared.shop_product.nil?

        closing = closing(listing) or return []
        refused = SuccessorCandidate.where(prepared_product_id: prepared.id, status: "refused").pluck(:successor_id)
        studios, characters = names(prepared.hold, prepared.shop_product.title, [ prepared.studio, listing.studio ], [ prepared.character, listing.character ])
        ids = new_side_rows(listing).filter_map { |id, studio, character| id if names_agree?(studio, character, studios, characters) }
        ids -= refused + [ prepared.id ]
        return [] if ids.empty?

        PreparedProduct.where(id: ids).includes(*PRELOAD).order(:id).filter_map do |successor|
          next unless self.class.new_side?(successor) && successor.variants.any?(&:active?) && !other_statue?(successor, prepared)

          pairing(prepared, successor, closing)
        end
      end

      # How the listing is known as an old side (Closing), nil where it is
      # none. In this order, since a delisted listing is "discontinued" too
      # (Synchronization::ProductSync#not_found) and a pre-order that is
      # gone stays a pre-order:
      # 1. a pre-order that closed (CLOSED, or delisted);
      # 2. gone: delisted, after NOT_FOUND_THRESHOLD "not found" answers;
      # 3. shown as discontinued at its last reading.
      # A listing that is only sold out and was no pre-order is none.
      def closing(listing)
        return nil unless listing && (listing.delisted? || CLOSED.include?(listing.availability))

        pre_order = known_pre_order(listing)
        return Closing.new(known_as: "pre_order", pre_order: pre_order) if pre_order
        return Closing.new(known_as: "gone", pre_order: nil) if listing.delisted?

        Closing.new(known_as: "discontinued", pre_order: nil) if listing.availability == "discontinued"
      end

      # The variants of a product of the shop and of a new listing paired by
      # the rule, as a candidate, whatever else the rule says (a person's
      # join checks the rest itself); nil where no variant pairs, but for a
      # product taken in for its stock whose variants code cannot tell.
      def pairing(old, successor, closing = closing(old.supplier_product))
        taken_in = TakenIn.new(old) if old.stock_only?
        reads = taken_in.variants.index_by(&:variant) if taken_in
        old_variants = reads ? reads.keys : old.variants.select { |variant| variant.active? || variant.shop_variant }
        new_variants = successor.variants.select(&:active?)
        old_by = (reads ? reads.values.select(&:told?).map(&:variant) : old_variants).group_by { |variant| key(reads ? reads[variant] : variant) }
        new_by = new_variants.group_by { |variant| key(variant) }
        # One to one: a key two variants of one side share pairs nothing.
        pairs = (old_by.keys & new_by.keys).filter_map do |key|
          Pair.new(old: old_by[key].first, new: new_by[key].first, read: reads&.fetch(old_by[key].first)) if old_by[key].one? && new_by[key].one?
        end
        return nil if pairs.empty? && !taken_in&.open_to?(new_variants)

        unpaired = {
          "product" => (old_variants - pairs.map(&:old)).map(&:variant_key), "listing" => (new_variants - pairs.map(&:new)).map(&:variant_key)
        }
        complete = pairs.any? && unpaired.values.all?(&:empty?) && pairs.all?(&:stated?)
        Candidate.new(
          product: old, listing: old.supplier_product, successor: successor, new_listing: successor.supplier_product, pairs: pairs,
          unpaired: unpaired, complete: complete, pre_order: closing&.pre_order, known_as: closing&.known_as
        )
      end

      private

      # [prepared product ID, [its studio, its listing's], [its character, its listing's]]
      # of every product of the shop on none of the other holds (OLD_HOLDS)
      # whose primary listing is another closed listing of the supplier.
      def old_side_rows(listing)
        PreparedProduct.where(hold: OLD_HOLDS).joins(:shop_product).joins(primary_source: :product)
                       .where(products: { supplier_id: listing.supplier_id }).where.not(products: { id: listing.id })
                       .where("products.delisted_at IS NOT NULL OR products.availability IN (?)", CLOSED)
                       .pluck(:id, :hold, "shop_products.title", :studio, "products.studio", :character, "products.character")
                       .map { |id, hold, title, studio, listing_studio, character, listing_character| [ id, *names(hold, title, [ studio, listing_studio ], [ character, listing_character ]) ] }
      end

      # The studios and the characters a product of the shop is known by: its
      # own and its listing's, and of one taken in for its stock, whose own
      # nobody prepared, those the shop's title names (TakenIn.names).
      def names(hold, title, studios, characters)
        return [ studios, characters ] unless hold == "stock_only"

        TakenIn.names(title).then { |studio, name| [ [ *studios, studio ], [ *characters, name ] ] }
      end

      # [prepared product ID, studio, character] of the new listings of the
      # supplier in stock whose prepared product is not in the shop.
      def new_side_rows(listing)
        PreparedProduct.where(hold: nil).where.missing(:shop_product).joins(primary_source: :product)
                       .where(products: { supplier_id: listing.supplier_id, availability: "in_stock", delisted_at: nil })
                       .where.not(products: { published_at: nil }).where.not(products: { id: listing.id })
                       .pluck(:id, "products.studio", "products.character")
      end

      # studio and character: the new listing's; studios and characters: the
      # product's and its listing's.
      def names_agree?(studio, character, studios, characters)
        studio = studio_key(studio)
        studio.present? && Names.person_key(character).present? &&
          studios.any? { |name| studio_key(name) == studio } && characters.any? { |name| Names.same_person?(character, name) }
      end

      # Kept for the question: many closed listings are of few studios.
      def studio_key(name) = (@studio_keys ||= {})[name] ||= Names.studio_key(name)

      # "title" or "recorded" where the listing was a pre-order, nil
      # otherwise: its title first, else one query.
      def known_pre_order(listing)
        return "title" if listing.original_title.to_s.match?(WarehouseLocation::PREORDER_TITLE)

        "recorded" if last_open_availability(listing) == "preorder"
      end

      # The last availability the feed recorded for the listing that was not
      # a closed one: what it was before it closed.
      def last_open_availability(listing)
        ProductChange.where(product_id: listing.id)
                     .where("(change_type = 'availability_change' AND field_name = 'availability') OR change_type = 'delisted'")
                     .order(detected_at: :desc, id: :desc).pluck(:change_type, :previous_value)
                     .map { |type, value| type == "delisted" ? (value["availability"] if value.is_a?(Hash)) : value }
                     .find { |value| value.is_a?(String) && !SILENT.include?(value) }
      end

      def other_statue?(successor, product)
        shop_id = product.shop_product&.shopify_product_id
        successor.other_statues.any? { |row| row.shopify_product_id == shop_id }
      end

      def key(variant) = [ variant.scale, variant.edition, variant.color ].map { |value| Names.slug(value) }
    end
  end
end
