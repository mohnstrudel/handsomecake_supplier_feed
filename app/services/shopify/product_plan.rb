module Shopify
  # What a prepared product would be in the shop: every value that would be
  # written, the entry of the shop each reference points to, and what stands
  # in the way.
  #
  #   plan = Shopify::ProductPlan.call(prepared)
  #   plan.blocked?   # nothing may be written while a problem blocks
  #
  # Building a plan reads the database and nothing else: the prepared
  # product and the shop's references as they were last read. It sends
  # nothing and writes nothing. Whether the shop already has a product with
  # one of the SKUs is the one question that needs the shop; it is asked
  # only when an `existing` reader is given (Shopify::ExistingProducts).
  #
  # A value the shop has no entry for is a problem, never a new entry and
  # never a guess: an edition, a scale, a studio or a franchise the shop
  # does not know stops the product until a person has dealt with it.
  class ProductPlan
    TAG = "SMM".freeze
    TEMPLATE = "free-shipping-product".freeze
    STATUS = "DRAFT".freeze
    # The most a new variant starts with (owner, 2026-12-08): the cap of the
    # stock rule, which gives the starting stock (Stock::Policy.starting).
    STARTING_STOCK = Stock::Policy::CAP
    # What blocks the plan of a product a hold keeps every run off (PreparedProduct::HOLDS).
    HOLD_WORDING = {
      "paused" => "A person paused the product.", "excluded" => "A person excluded the product.",
      "joined" => "The listing was joined into another product of the shop, which reads it now.",
      "stock_only" => "The product was taken in for its stock alone: nothing else of it is written."
    }.freeze
    # What blocks the plan of a product taken in for its stock alone (#51):
    # one problem of its own, in place of "on_hold" and "not_ready", because
    # a refill passes it (Plan#refills?).
    STOCK_ONLY = "stock_only".freeze
    # What blocks the plan of a product in review that is active in the shop,
    # in place of "not_ready": its review is open, and a refill passes it
    # (owner, 2026-12-30, #182).
    REVIEW_OPEN = "review_open".freeze
    REFILL_PASSES = [ STOCK_ONLY, REVIEW_OPEN ].freeze
    # The prepared attribute of a variant and the name of its option in the shop.
    OPTIONS = { "edition" => "Edition", "scale" => "Scale", "color" => "Color" }.freeze
    OPTION_NAMES = {
      "de" => { "Edition" => "Edition", "Scale" => "Maßstab", "Color" => "Farbe" },
      "fr" => { "Edition" => "Édition", "Scale" => "Échelle", "Color" => "Couleur" }
    }.freeze
    # The import layer's name of a place and the handle of the shop's entry
    # for it. The entry itself is read from the shop.
    WAREHOUSE_HANDLES = {
      Imports::WarehouseLocation::IN_PRODUCTION => "in-production",
      Imports::WarehouseLocation::WAREHOUSE_CHINA => "warehouse-china"
    }.freeze
    PREORDER_GROUP = "Partial Payments".freeze
    # The name of the app a selling plan group belongs to, as the shop gives it.
    SEAL = /\ASeal\b/i
    # The product type says what the object is, not where its character
    # comes from: a statue of a game character is a figurine, not a video
    # game. The category the shop files the franchise under decides which.
    # "Books & Films" and "Other": owner, 2026-12-11 (#26, question 1).
    PRODUCT_TYPES = {
      "Anime and Manga" => "Collectibles > Comics > Figurines",
      "Computer Games" => "Collectibles > Video Games > Figurines",
      "Books & Films" => "Collectibles > Figurines",
      "Other" => "Collectibles > Figurines"
    }.freeze
    # Shopify's standard product category of every product the import
    # creates (owner, 2026-12-11; #26, question 1), by its full name in
    # Shopify's taxonomy. Its ID is read with the references
    # (References#standard_category), never written here. It does not
    # depend on the franchise or the category the shop files it under.
    STANDARD_CATEGORY = "Arts & Entertainment > Hobbies & Creative Arts > Collectibles".freeze
    # References older than this are read again before a plan counts.
    MAX_AGE = 24.hours

    Problem = Data.define(:code, :detail, :blocks)

    # What a push would write, as opposed to when the plan was built and what
    # the shop was found to have: the parts Plan#digest covers.
    WRITTEN = %w[prepared_id target product variants metafields media translations publications stock_location selling_plan creates].freeze

    # matches: the products of the shop that were found for the prepared one
    # (Shopify::ExistingProducts::Match as hashes), nil when the shop was not
    # asked.
    Plan = Data.define(
      :prepared_id, :built_at, :references_read_at, :target, :product, :variants, :metafields, :media, :translations,
      :publications, :stock_location, :selling_plan, :creates, :problems, :matches
    ) do
      # "complete": the shop has the product (target says which), and only
      # what it lacks is added (Shopify::Completion). "create": a new draft.
      def action = target ? "complete" : "create"
      def blocked? = problems.any?(&:blocks)
      # Whether a maintenance run may refill the stock: the one place that
      # says so, for the run (Maintenance) and for what the scheduled run
      # takes (MaintenanceCheck). A product taken in for its stock alone
      # follows the same stock rule as every other (owner, 2026-12-24, #51),
      # so its hold does not keep a refill back, and neither does an open review
      # once the shop sells the product (owner, 2026-12-30, #182); both still
      # keep back all else (#blocked?). Whatever else blocks a plan holds the refill too: the
      # shop's references missing or too old (they name the location), a
      # pause, an exclusion, a join, a draft that is not ready, a step that
      # failed or waits.
      def refills? = blockers.all? { |problem| REFILL_PASSES.include?(problem.code) }
      def blockers = problems.select(&:blocks)
      def notes = problems.reject(&:blocks)
      def skus = variants.filter_map { |variant| variant["sku"] }

      # The same digest means the same values would be written to the same
      # product. It is built from the database alone, so a plan built without
      # asking the shop has the digest of one built with it.
      def digest = Imports::Fingerprint.digest(as_json.slice(*WRITTEN))

      def as_json(*)
        to_h.merge(problems: problems.map(&:to_h), built_at: built_at.utc.iso8601, references_read_at: references_read_at&.utc&.iso8601).as_json
      end
    end

    # readings: what became of the supplier's listings a push read again
    # just now for the starting stock (Shopify::ListingReading#told), by
    # listing ID: what stock_undecided says where one is still not decided.
    # reference_reading: what became of the shop's references a push set out
    # to read again just now (Shopify::ReferenceReading::Outcome#sentence):
    # what references_missing and references_outdated say where they still are.
    def self.call(prepared, references: References.latest, existing: nil, now: Time.current, readings: {}, reference_reading: nil)
      new(prepared, references, existing, now, readings, reference_reading).call
    end

    # Whether nothing in the product itself stops a push: no hold, prepared
    # and eligible (#check_state says what stops it).
    def self.plannable?(prepared) = !prepared.held? && prepared.ready? && prepared.eligibility == "eligible"

    # What product_category_missing says of a search for the standard
    # category (References#standard_category_search) that found none, or
    # several: no category is guessed. The task that reads the references
    # says the same.
    def self.category_missing(search)
      found = search.data["found"].to_i
      read = "(the references read at #{search.read_at.utc.iso8601}, searched for \"#{search.data['search']}\")"
      if found.zero?
        "Shopify's taxonomy has no category with the full name \"#{STANDARD_CATEGORY}\" #{read}: a new product is created with this category " \
          "or not at all. Where Shopify renamed it, the owner names the new full name (Shopify::ProductPlan::STANDARD_CATEGORY)."
      else
        "Shopify's taxonomy has #{found} categories with the full name \"#{STANDARD_CATEGORY}\" #{read}: which one is meant is not guessed, " \
          "and a new product is created with this category or not at all."
      end
    end

    # A decimal as the API takes it: "630.00". No Float is involved. The
    # maintenance run writes the prices of a discount with it too.
    def self.amount(value)
      return nil if value.nil?

      whole, fraction = value.round(2).to_s("F").split(".")
      "#{whole}.#{fraction.to_s.ljust(2, '0')}"
    end

    def initialize(prepared, references, existing, now, readings = {}, reference_reading = nil)
      @prepared = prepared
      @references = references
      @existing = existing
      @now = now
      @readings = readings
      @reference_reading = reference_reading
      @problems = []
      # Entries the shop lacks and the import may create: a studio, nothing else.
      @creates = []
      @matches = nil
    end

    # A product that is excluded or not prepared yet has no plan: what it
    # lacks is the preparation's business, not the shop's.
    PLANNED_STATES = %w[ready review].freeze

    def call
      check_state
      check_references
      unless PLANNED_STATES.include?(@prepared.state)
        return Plan.new(
          prepared_id: @prepared.id, built_at: @now, references_read_at: @references.read_at, target: target, product: nil, variants: [],
          metafields: [], media: [], translations: [], publications: [], stock_location: nil, selling_plan: nil, creates: [], problems: @problems,
          matches: nil
        )
      end

      variants = build_variants
      check_shop(variants)
      Plan.new(
        prepared_id: @prepared.id, built_at: @now, references_read_at: @references.read_at, target: target,
        product: product, variants: variants, metafields: metafields, media: media, translations: translations,
        publications: publications, stock_location: stock_location, selling_plan: selling_plan, creates: @creates, problems: @problems,
        matches: @matches
      )
    end

    private

    def blocker(code, detail) = @problems << Problem.new(code: code, detail: detail, blocks: true)
    def note(code, detail) = @problems << Problem.new(code: code, detail: detail, blocks: false)

    def check_state
      return if self.class.plannable?(@prepared)

      return blocker(STOCK_ONLY, HOLD_WORDING.fetch("stock_only")) if @prepared.stock_only?

      blocker("on_hold", HOLD_WORDING.fetch(@prepared.hold)) if @prepared.held?
      return if @prepared.ready? && @prepared.eligibility == "eligible"

      reasons = (@prepared.exclusion_reasons + @prepared.open_review_reasons).map { |reason| reason["code"] }.uniq
      published = @prepared.review? && @prepared.eligibility == "manual_review" && !@prepared.held? && @prepared.shop_product&.active?
      blocker(published ? REVIEW_OPEN : "not_ready", "The prepared product is in state \"#{@prepared.state}\"#{": #{reasons.join(', ')}" if reasons.any?}.")
    end

    # A push reads them again before it builds its plan (owner, 2026-12-11):
    # these say what became of that reading, and name the task only where
    # it did not go through. A reading stored before Shopify's standard
    # category was looked for is too old as well (ReferenceReading.due?).
    def check_references
      if @references.empty?
        blocker("references_missing", "No reading of the shop's references is stored#{unread || ': a push reads them before it builds its plan.'}")
      elsif @references.read_at < @now - MAX_AGE
        blocker(
          "references_outdated",
          "The shop's references were read at #{@references.read_at.utc.iso8601}, more than #{MAX_AGE.in_hours.to_i} hours ago" \
          "#{unread || ': a push reads them again before it builds its plan.'}"
        )
      elsif @references.standard_category_search.nil?
        blocker(
          "references_outdated",
          "The shop's references were read at #{@references.read_at.utc.iso8601}, before a reading looked for Shopify's standard category" \
          "#{unread || ': a push reads them again before it builds its plan.'}"
        )
      end
    end

    def unread = (". #{@reference_reading}" if @reference_reading)

    # The product of the shop this one is, when that is known.
    def target
      link = @prepared.shop_product or return nil

      { "id" => link.shopify_product_id, "origin" => link.origin, "basis" => link.basis, "title" => link.title }
    end

    def active = (@active ||= @prepared.active_variants.sort_by { |variant| [ variant.position, variant.id ] })

    # An attribute is an option of the product only where the variants differ in it.
    def option_attributes
      @option_attributes ||= active.size > 1 ? OPTIONS.keys.select { |attribute| active.map { |variant| variant[attribute] }.uniq.size > 1 } : []
    end

    def build_variants
      blocker("no_variant", "The prepared product has no active variant.") if active.empty?
      rows = active.map do |variant|
        label = variant.name.presence || variant.variant_key
        blocker("sku_missing", "Variant \"#{label}\" has no SKU.") if variant.sku.blank?
        blocker("price_missing", "Variant \"#{label}\" has no price (#{variant.price_status}).") unless variant.priced?
        blocker("cost_missing", cost_missing(variant, label)) if variant.priced? && variant.cost_per_item_eur.nil?
        {
          "key" => variant.variant_key, "name" => label, "sku" => variant.sku.presence,
          "price" => (amount(variant.price_eur) if variant.priced?), "cost" => amount(variant.cost_per_item_eur),
          "options" => option_attributes.to_h { |attribute| [ OPTIONS.fetch(attribute), variant[attribute] ] },
          # What the variant is, also where it is no option: a variant of a
          # product the shop already has is recognised by it.
          "attributes" => OPTIONS.keys.to_h { |attribute| [ attribute, variant[attribute].presence ] }.compact,
          "tracked" => true, "inventoryPolicy" => "DENY", "weight" => 0, "quantity" => starting_stock(variant, label)
        }
      end
      rows.each do |row|
        row["options"].each { |name, value| blocker("option_value_missing", "Variant \"#{row['name']}\" has no value for the option #{name}, which other variants have.") if value.blank? }
      end
      blocker("variants_indistinct", "The variants cannot be told apart by edition, scale and colour.") if rows.size > 1 && rows.map { |row| row["options"] }.uniq.size < rows.size
      rows
    end

    # From 1000 USD on the price rules name no shipping: the cost is there
    # once a person entered one (owner, 2026-12-11).
    def cost_missing(variant, label)
      return "Variant \"#{label}\" has no cost per item." unless variant.manual_shipping?

      "Variant \"#{label}\" has no cost per item: from #{Pricing::Rules::MANUAL_FROM_USD} USD on the price rules name no shipping. " \
        "Enter its shipping cost next to its price on the tab \"Prepared data\"."
    end

    # The starting stock of a variant of a new product, by the stock rule
    # (docs/SHOPIFY.md, "Stock"): up to 2 while the supplier delivers, fewer
    # where it states fewer, 0 when it sold out. Where what the supplier has
    # is not known, or its listing closed or is gone, there is none, and the
    # product is not created (Stock::Policy.starting: the 0 a closed listing
    # gives a product the shop has is not a starting stock). A product the
    # shop has keeps its stock: only a maintenance run writes that.
    def starting_stock(variant, label)
      return nil if target

      @supply ||= Stock::Supply.new(now: @now).for(active)
      supplier = @supply.fetch(variant.id)
      quantity = Stock::Policy.starting(supplier, cap: STARTING_STOCK).target
      if quantity.nil?
        blocker("stock_undecided", [ "Variant \"#{label}\" gets no starting stock: #{supplier.detail}", next_reading(supplier) ].compact.join(" "))
      elsif quantity.zero?
        note("starting_stock_zero", "Variant \"#{label}\" is created with stock 0: #{supplier.detail}")
      end
      quantity
    end

    # What becomes of the listings behind an undecided variant: what a push
    # found reading them just now, or who reads them. A push reads a listing
    # again only where nothing but the age of its reading leaves the variant
    # undecided; a person reads any other with the listing's button.
    def next_reading(supplier)
      told = supplier.listings.filter_map { |id| @readings[id] }.uniq
      return told.join(" ") if told.any?
      return "A push reads it again before it creates the product." if supplier.stale.any?
      return nil if supplier.closed? || supplier.listings.empty?

      "#{ListingReading::BUTTON} reads it again."
    end

    # A product the shop has and that is not the linked one stands in the
    # way: of a new product because it would be a second one, and of a
    # completion because the link may point at the wrong one of the two.
    # Only a person's word that it is another statue lifts that (owner,
    # 2026-12-09): no theme, no numbered SKU and no model answer does.
    # A match only the wider rule of #104 finds (Match#wider?) stops a new
    # product. Beside a link it is a note (owner, 2026-12-22): the second
    # product, if it is one, exists already, and stopping the refill and
    # the price of the linked one would not undo that. A person looks at it
    # either way.
    # Where the shop was not read completely, whether it has the product is
    # not known: that blocks like a product it has, and names no matches.
    def check_shop(variants)
      return unless @existing

      begin
        found = @existing.matches(**ExistingProducts.asked(@prepared, skus: variants.filter_map { |variant| variant["sku"] }, vendor: studio_entry&.name))
      rescue NotReadError => e
        return blocker(e.code, "#{e.message} Whether the shop has another product like this one is not known: nothing is created, completed or activated until it was read.")
      end
      @matches = found.map { |match| match.to_h.stringify_keys }
      others = @prepared.other_statues.index_by(&:shopify_product_id)
      found.reject { |match| match.product_id == @prepared.shop_product&.shopify_product_id }.each do |match|
        place = "(#{match.status.to_s.downcase}, #{match.product_id})"
        next other_statue(match, others[match.product_id], place) if others.key?(match.product_id)

        case match.basis
        when "sku" then blocker("sku_in_shop", "The shop already has the SKU #{match.sku}: \"#{match.title}\" #{place}.")
        when "title" then blocker("title_in_shop", "The shop already has a product with this title #{place}.")
        else similar(match, place)
        end
      end
    end

    # A product of the shop whose studio and name agree with ours, and what agreed.
    def similar(match, place)
      found = "\"#{match.title}\" #{place}. #{Likeness.sentence(match.agreed)}"
      if match.wider? && @prepared.shop_product
        note("similar_beside_link", "The shop has another product of this studio that may be this statue: #{found} This product keeps its link; say whether that one is another statue.")
      elsif match.wider?
        blocker("similar_in_shop", "The shop has a product of this studio that may be this statue: #{found}")
      else
        blocker("similar_in_shop", "The shop has a product of this studio that names the character: #{found}")
      end
    end

    # A product of the shop a person said is another statue is a note. What
    # the two must not share still stands in the way, until the product was
    # prepared again and is numbered (Imports::SkuAssignment; owner,
    # 2026-12-09: the second statue is the "2.0", in the SKU and the title).
    def other_statue(match, other, place)
      said = "#{other.decided_by} said it is another statue"
      note("other_statue_in_shop", "The shop has \"#{match.title}\" #{place}, found by #{match.bases.join(', ')}: #{said}.")
      if match.sku?
        # Two products of the shop never share a SKU.
        blocker(
          "sku_of_other_statue",
          "\"#{match.title}\" #{place} has the SKU #{match.skus.join(', ')}, and #{said}: this product needs a SKU of its own. " \
          "It gets one when it is prepared again; a SKU a person set is changed by a person."
        )
      end
      # A product the shop has keeps its title anyway.
      return unless match.titled? && @prepared.shop_product.nil?

      blocker(
        "title_of_other_statue",
        "\"#{match.title}\" #{place} has this title, and #{said}: this product needs a title of its own. " \
        "It gets a number when it is prepared again; a title a person set is changed by a person."
      )
    end

    def product
      blocker("title_missing", "The prepared product has no title.") if @prepared.title.blank?
      html = Imports::DescriptionHtml.render(@prepared.copy, versions: @prepared.version_lines_for("en"))
      blocker("description_missing", "The prepared product has no description.") if html.nil?
      {
        "title" => @prepared.title.presence, "descriptionHtml" => html, "vendor" => studio_entry&.name || @prepared.studio.presence,
        "productType" => product_type, "category" => standard_category, "tags" => [ TAG ], "templateSuffix" => TEMPLATE, "status" => STATUS
      }
    end

    # Shopify's standard category (STANDARD_CATEGORY) of a product the
    # import creates or created: { "id", "fullName" } as the references
    # found it. A product the shop had before gets none and is compared with
    # none (owner, 2026-12-11: as for the tag and the template). A new
    # product is created with it or not at all.
    def standard_category
      link = target
      return nil if link && link["origin"] != "created"

      found = @references.standard_category
      return { "id" => found.shop_id, "fullName" => found.name } if found

      search = @references.standard_category_search
      # No reading, or one from before the search: check_references says so.
      blocker("product_category_missing", self.class.category_missing(search)) if search && link.nil?
      nil
    end

    # The category the shop's other products of the franchise carry. Where
    # they do not say (the shop has none of the franchise, or they do not
    # agree), the one a person chose for the franchise on the page
    # "Franchises" (#115): the shop's own products come first.
    def category
      return @category if defined?(@category)

      @category = franchise_entry&.data&.dig("category").presence || @prepared.franchise&.category.presence
    end

    def product_type
      type = PRODUCT_TYPES[category]
      return type if type

      reason =
        if category then "there is no rule for the category \"#{category}\""
        elsif franchise_entry.nil? then "the franchise is not in the shop"
        elsif franchise_entry.data["categories"].present? then "the shop's products of \"#{franchise_entry.name}\" do not agree on a category"
        else "the shop has no product of \"#{franchise_entry.name}\" with a category"
        end
      note("product_type_open", "Product type #{category ? 'stays' : 'and category stay'} empty: #{reason}.")
      nil
    end

    # --- metafields -------------------------------------------------------

    def metafields
      [
        single("franchise", franchise_entry),
        single("manufacturer", studio_entry, pending: @creates.detect { |entry| entry["metafield"] == "manufacturer" }),
        list("scale", "scale_not_in_shop", "scale"),
        list("edition", "edition_not_in_shop", "edition"),
        list("color", "color_not_in_shop", "colour"),
        single("warehouse_location", warehouse_entry),
        release_date,
        plain("dimensions", "single_line_text_field", dimensions_text),
        plain("edition_size", "single_line_text_field", @prepared.edition_size&.to_s),
        plain("category", "single_line_text_field", category)
      ].compact
    end

    # The definition of a field with the type the import writes, or nil
    # with a note: a field the shop does not define is left out.
    def definition(key, type)
      found = @references.definition(key)
      if found.nil?
        note("metafield_undefined", "The shop defines no metafield #{References::NAMESPACE}.#{key}: it is left out.") unless @references.empty?
      elsif found.data["type"] != type
        note("metafield_type", "#{References::NAMESPACE}.#{key} is a #{found.data['type']} in the shop, not a #{type}: it is left out.")
      else
        return found
      end
      nil
    end

    def field(key, type, value, shows) = { "namespace" => References::NAMESPACE, "key" => key, "type" => type, "value" => value, "shows" => shows }

    # pending: an entry that does not exist yet and is created before the
    # product is written. The field has no value until then.
    def single(key, entry, pending: nil)
      return nil unless (entry || pending) && definition(key, "metaobject_reference")
      return field(key, "metaobject_reference", entry.shop_id, entry.name) if entry

      field(key, "metaobject_reference", nil, "#{pending['name']} (entry to be created)").merge("pending" => pending["type"])
    end

    # One entry of the shop per distinct value of the active variants.
    def list(key, code, word)
      values = active.filter_map { |variant| variant[key].presence }.uniq
      return nil if values.empty?

      found = definition(key, "list.metaobject_reference") or return nil
      type = found.data["points_to"]
      entries = values.filter_map do |value|
        @references.entry(type, value) || (blocker(code, "The shop has no #{word} \"#{value}\" (#{type}). Entries are not created automatically.") && nil)
      end
      return nil if entries.empty?

      field(key, "list.metaobject_reference", entries.map(&:shop_id), entries.map(&:name).join(", "))
    end

    def plain(key, type, value)
      return nil if value.blank?

      found = definition(key, type) or return nil
      choices = found.data["choices"]
      return note("metafield_choice", "\"#{value}\" is not among the choices of #{References::NAMESPACE}.#{key}: it is left out.") && nil if choices && choices.exclude?(value)

      field(key, type, value, value)
    end

    # A date that stands in for one the supplier did not name says so: it
    # is good enough for a new draft and no fact to add to a product the
    # shop already has.
    def release_date
      field = plain("release_date", "date", @prepared.release_date&.iso8601) or return nil

      @prepared.release_date_basis == "fallback" ? field.merge("assumed" => true) : field
    end

    def entry_type(key) = @references.definition(key)&.data&.dig("points_to")

    def franchise_entry
      return @franchise_entry if defined?(@franchise_entry)

      franchise = @prepared.franchise
      type = @references.franchise_type
      @franchise_entry = (franchise && type && @references.franchise_entry(franchise)) || nil
      blocker("franchise_not_in_shop", "\"#{franchise.name}\" is not a franchise entry of the shop.") if franchise && type && @franchise_entry.nil?
      @franchise_entry
    end

    def studio_entry
      return @studio_entry if defined?(@studio_entry)

      type = entry_type("manufacturer")
      @studio_entry = type && @prepared.studio.present? ? @references.entry(type, @prepared.studio) : nil
      if @prepared.studio.blank?
        blocker("studio_missing", "The prepared product names no studio.")
      elsif type && @studio_entry.nil?
        # The one kind of entry a push may create (owner, 2026-12-08), the scheduled run's included (owner, 2026-12-27, #159).
        name = @prepared.studio.to_s.squish
        note("studio_to_create", "\"#{name}\" is not among the shop's #{@references.entries(type).size} manufacturer entries (#{type}): the entry is created with the product.")
        # A person reads it and decides; the scheduled run leaves such a product to a person (DraftCheck).
        @references.studios_alike(name).each { |entry, why| note("studio_alike", "The shop has the studio \"#{entry.name}\", which may be \"#{name}\": #{why}.") }
        @creates << { "type" => type, "name" => name, "metafield" => "manufacturer" }
      end
      @studio_entry
    end

    def warehouse_entry
      place = @prepared.warehouse_location.presence
      return note("warehouse_location_open", "The prepared product says nothing about where the goods are: the warehouse location stays empty.") && nil unless place

      type = entry_type("warehouse_location") or return nil
      handle = WAREHOUSE_HANDLES[place]
      entry = handle && @references.entry_by_handle(type, handle)
      blocker("warehouse_location_not_in_shop", "The shop has no warehouse location entry for \"#{place}\"#{" (handle #{handle})" if handle}.") if entry.nil?
      entry
    end

    # "H33 W11 D11 cm", as the shop's products have it, and per variant
    # where the variants differ.
    def dimensions_text
      own = measure(@prepared.dimensions)
      return own if own

      texts = active.map { |variant| [ variant, measure(variant.dimensions) ] }.select(&:last)
      return nil if texts.empty?
      return texts.first.last if texts.map(&:last).uniq.one?

      texts.map { |variant, text| "#{option_attributes.filter_map { |attribute| variant[attribute] }.join(' ').presence || variant.name}: #{text}" }.join(" | ")
    end

    def measure(dimensions)
      dimensions = dimensions.to_h
      parts = { "height" => "H", "width" => "W", "depth" => "D" }.filter_map { |key, letter| "#{letter}#{number(dimensions[key])}" if dimensions[key] }
      "#{parts.join(' ')} #{dimensions['unit'].presence || 'cm'}" if parts.any?
    end

    def number(value) = value.to_f == value.to_i ? value.to_i.to_s : value.to_s

    # --- everything else ----------------------------------------------------

    def media
      images = @prepared.approved_images.sort_by { |image| [ image.position, image.id ] }
      blocker("no_image", "No image of the product is approved.") if images.empty?
      images.map do |image|
        source = image.product_image
        { "position" => image.position, "url" => source.original_url.presence || source.source_url, "alt" => @prepared.title }
      end
    end

    def translations
      @references.translation_locales.filter_map do |locale|
        html = Imports::DescriptionHtml.render(@prepared.translations.to_h[locale], language: locale, versions: @prepared.version_lines_for(locale))
        next note("translation_missing", "The shop publishes \"#{locale}\", and the product has no text in it.") && nil if html.nil?

        {
          "locale" => locale, "title" => Imports::Title.localize(@prepared.title, locale), "descriptionHtml" => html,
          "options" => option_attributes.to_h { |attribute| [ OPTIONS.fetch(attribute), OPTION_NAMES.dig(locale, OPTIONS.fetch(attribute)) || OPTIONS.fetch(attribute) ] }
        }
      end
    end

    def publications
      channels = @references.publications.map { |row| { "id" => row.shop_id, "name" => row.name } }
      blocker("no_sales_channel", "No sales channel of the shop is known.") if channels.empty? && !@references.empty?
      channels
    end

    def stock_location
      location = @references.stock_location
      blocker("stock_location_unclear", "The shop has #{@references.locations.size} locations and not exactly one active one of its own: where the starting stock goes has to be said.") if location.nil? && !@references.empty?
      { "id" => location.shop_id, "name" => location.name } if location
    end

    # A pre-order is paid in instalments. Shopify lets only the app that
    # created a selling plan group add products to it; a group of Seal
    # Subscriptions takes a product through Seal's own API (Seal::Client).
    def selling_plan
      return nil unless @prepared.warehouse_location == Imports::WarehouseLocation::IN_PRODUCTION

      group = @references.selling_plan_group(PREORDER_GROUP)
      return note("selling_plan_group_missing", "The shop has no selling plan group \"#{PREORDER_GROUP}\".") && nil if group.nil?

      owner = group.data["app"].presence
      via = if group.data["own"] then "shopify"
      elsif owner.to_s.match?(SEAL) then "seal"
      end
      case via
      when "seal" then note("selling_plan_through_seal", "\"#{group.name}\" belongs to #{owner}: the product is added to it through Seal's API, not Shopify's.")
      when nil then note("selling_plan_by_hand", "\"#{group.name}\" belongs to #{owner || 'another app'}: this app cannot add the product to it.")
      end
      { "id" => group.shop_id, "name" => group.name, "app" => owner, "assignable" => group.data["own"] == true, "via" => via }
    end

    def amount(value) = self.class.amount(value)
  end
end
