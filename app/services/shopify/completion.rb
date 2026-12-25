module Shopify
  # What a product the shop already has still lacks of its plan.
  #
  #   state = Shopify::ProductState.read(plan.target["id"], locales: references.translation_locales)
  #   completion = Shopify::Completion.call(plan, state)
  #   completion.additions   # what would be written
  #   completion.kept        # where the shop says something else: left alone
  #
  # Only gaps are filled (owner, 2026-12-08). A value the shop has is never
  # replaced, also where the plan says something else: a person or an
  # earlier import chose it. Title, status, tags, template, prices and stock
  # are not touched at all. It compares two things it is given and sends
  # nothing.
  #
  # The status has its own way: a draft the import created is activated by a
  # run of its own, which this class only tells whether the draft is what
  # the plan says (Shopify::Push, docs/SHOPIFY.md "Activating a draft").
  #
  # One exception (owner, 2026-12-09): a SKU the import wrote itself and the
  # shop still has as written gives way to the planned one, when the
  # operator asked for that in this run. `own_skus` names those SKUs; a SKU
  # that is not among them was set or changed by a person and stays.
  class Completion
    # field:  what is added ("variant.sku", "metafield.scale", "translation.de.title", …)
    # target: the ID in the shop the value belongs to
    # value:  what would be written
    # shows:  the same for a person
    Addition = Data.define(:field, :target, :value, :shows)
    Kept = Data.define(:field, :shop, :plan)

    Result = Data.define(:shop_product_id, :title, :status, :additions, :kept, :variants, :problems) do
      def blocked? = problems.any?(&:blocks)
      def nothing_missing? = additions.empty?
      def notes(*codes) = problems.select { |problem| codes.include?(problem.code) }
      # What the shop is not finished with, or gave up on.
      def image_trouble = notes("image_failed", "images_processing")

      def as_json(*)
        to_h.merge(additions: additions.map(&:to_h), kept: kept.map(&:to_h), problems: problems.map(&:to_h)).as_json
      end
    end

    # A description's words without its tags. One without any is a
    # description the shop does not have.
    def self.words(html) = html.to_s.gsub(/<[^>]*>/, " ").squish
    def self.empty_text?(html) = words(html).empty?

    def self.call(plan, state, references: References.latest, own_skus: [])
      new(plan, state, references, own_skus).call
    end

    def initialize(plan, state, references, own_skus)
      @plan = plan
      @state = state
      @references = references
      @own_skus = own_skus.map { |sku| sku.to_s.downcase }
      @additions = []
      @kept = []
      @problems = []
      @pairs = {}
    end

    def call
      raise ArgumentError, "The plan names no product of the shop." unless @plan.target

      if @state.nil?
        # A product that was linked and is gone was deleted by a person.
        blocker("shop_product_missing", "The shop no longer has #{@plan.target['id']}. It is not created again: a person decides what becomes of the product.")
      elsif @plan.product
        product_fields
        variants
        metafields
        media
        translations
        publications
        selling_plan
      end
      Result.new(
        shop_product_id: @plan.target["id"], title: @state&.title, status: @state&.status, additions: @additions, kept: @kept,
        variants: @pairs.transform_values { |variant| variant["id"] }, problems: @problems
      )
    end

    private

    def add(field, target, value, shows) = @additions << Addition.new(field: field, target: target, value: value, shows: shows.to_s)
    def keep(field, shop, plan) = @kept << Kept.new(field: field, shop: shop.to_s, plan: plan.to_s)
    def blocker(code, detail) = @problems << ProductPlan::Problem.new(code: code, detail: detail, blocks: true)
    def note(code, detail) = @problems << ProductPlan::Problem.new(code: code, detail: detail, blocks: false)

    def product_fields
      product = @plan.product
      if self.class.empty_text?(@state.description_html) && product["descriptionHtml"]
        add("product.descriptionHtml", @state.id, product["descriptionHtml"], "#{product['descriptionHtml'].size} characters")
      end
      { "vendor" => @state.vendor, "productType" => @state.product_type }.each do |field, shop|
        planned = product[field] or next
        if shop.blank? then add("product.#{field}", @state.id, planned, planned)
        elsif key(shop) != key(planned) then keep("product.#{field}", shop, planned)
        end
      end
      # Never changed, whatever they are.
      keep("product.title", @state.title, product["title"]) if product["title"] && @state.title != product["title"]
      keep("product.template", @state.template || "(none)", product["templateSuffix"]) if @state.template != product["templateSuffix"]
      missing = product["tags"] - @state.tags
      keep("product.tags", @state.tags.join(", ").presence || "(none)", missing.join(", ")) if missing.any?
      category
    end

    # Shopify's standard category is never added: the creating call sets it.
    # Only a product the import created is compared with it, so that a
    # write that lost it is not done and a draft that lacks it or has
    # another is not activated; a product the shop had before keeps
    # whatever it has, and its plan names none (ProductPlan#standard_category).
    def category
      planned = @plan.product["category"] or return
      return unless @plan.target["origin"] == "created"

      shop = @state.category
      return if shop && shop["id"] == planned["id"]

      keep("product.category", shop ? shop["fullName"] || shop["id"] : "(none)", planned["fullName"])
    end

    def text(html) = self.class.words(html)

    # --- variants -----------------------------------------------------------

    def variants
      @pairs = pair_variants
      @plan.variants.each do |row|
        shop = @pairs[row["key"]]
        if shop.nil?
          note("variant_not_in_shop", "Variant \"#{row['name']}\" was not found among the #{@state.variants.size} variants of the shop's product: nothing is added for it, and it is not created.")
          next
        end

        if shop["sku"].blank? then add("variant.sku", shop["id"], row["sku"], row["sku"]) if row["sku"]
        elsif row["sku"] && !shop["sku"].casecmp?(row["sku"]) then other_sku(shop, row)
        end
        if shop["cost"].nil? then add("variant.cost", shop["id"], row["cost"], "#{row['cost']} EUR") if row["cost"]
        elsif row["cost"] && decimal(shop["cost"]) != decimal(row["cost"]) then keep("variant.cost", shop["cost"], row["cost"])
        end
        keep("variant.price", shop["price"], row["price"]) if row["price"] && decimal(shop["price"]) != decimal(row["price"])
      end
    end

    def other_sku(shop, row)
      return keep("variant.sku", shop["sku"], row["sku"]) unless @own_skus.include?(shop["sku"].downcase)

      add("variant.sku", shop["id"], row["sku"], row["sku"])
      note("own_sku_replaced", "The SKU #{shop['sku']} was written by the import and is as it was written: #{row['sku']} takes its place.")
    end

    # Which variant of the shop a planned one is: { plan key => variant }.
    # A pair is made only where it is the one possibility.
    def pair_variants
      shop = @state.variants
      pairs = {}
      @plan.variants.each do |row|
        same = shop.select { |variant| variant["sku"] && row["sku"] && variant["sku"].casecmp?(row["sku"]) }
        pairs[row["key"]] = same.first if same.one?
      end
      rest = @plan.variants.reject { |row| pairs.key?(row["key"]) }
      free = shop - pairs.values
      # One planned variant and a product without options: there is nothing to tell apart.
      return pairs.merge(rest.first["key"] => free.first) if @plan.variants.one? && rest.one? && @state.default_variant_only? && free.one?

      candidates = rest.to_h { |row| [ row["key"], free.select { |variant| describes?(variant, row) } ] }
      candidates.each do |key, found|
        pairs[key] = found.first if found.one? && candidates.count { |_, others| others.include?(found.first) } == 1
      end
      pairs
    end

    # Everything the shop's variant says about itself is true of the planned one.
    def describes?(variant, row)
      values = variant["options"].reject { |name, value| name == ProductState::DEFAULT_OPTION && value == ProductState::DEFAULT_VALUE }.values
      values.any? && (values.map { |value| key(value) } - row["attributes"].values.map { |value| key(value) }).empty?
    end

    def key(value) = Imports::Names.title_key(value)

    def decimal(value)
      BigDecimal(value.to_s)
    rescue ArgumentError
      nil
    end

    # --- everything else ------------------------------------------------------

    def metafields
      @plan.metafields.each do |field|
        shop = @state.metafields[field["key"]]
        name = "metafield.#{field['key']}"
        if shop.nil? || shop["value"].blank?
          if field["assumed"]
            note("assumption_not_added", "The #{field['key'].tr('_', ' ')} #{field['shows']} is an assumption: it is not added to a product the shop already has.")
          else
            add(name, @state.id, field.slice("namespace", "key", "type", "value", "pending"), field["shows"])
          end
        elsif !same?(field, shop)
          keep(name, shown(shop), field["shows"])
        end
      end
    end

    # Whether the shop says the same. A text counts as the same however it
    # is spaced or capitalised ("H30 CM;" and "H30 cm"): it stays either way.
    def same?(field, shop)
      return key(shop["value"]) == key(field["value"]) if field["type"] == "single_line_text_field"
      return shop["value"].to_s == field["value"].to_s unless field["type"].start_with?("list.")

      Array(JSON.parse(shop["value"])).sort == Array(field["value"]).sort
    rescue JSON::ParserError
      false
    end

    # An entry of the shop by its name, where the references know it.
    def shown(shop)
      ids = shop["type"].to_s.start_with?("list.") ? Array(JSON.parse(shop["value"])) : [ shop["value"] ]
      ids.map { |id| (@references.entry_by_id(id)&.name if id.to_s.start_with?("gid://")) || id }.join(", ")
    rescue JSON::ParserError
      shop["value"].to_s
    end

    # Images are sent once, to a product that has none. What the shop then
    # makes of them is read, not assumed: an image it accepted is processed
    # afterwards and may fail. A failed image is not sent again, and none is
    # removed: both are a person's to settle in the shop.
    def media
      return add("media", @state.id, @plan.media, "#{@plan.media.size} approved images") if @state.media_count.zero? && @plan.media.any?

      total = @state.media_count
      failed = @state.media_failed
      if failed.any?
        reasons = failed.flat_map { |image| image["errors"] }.uniq.join("; ").truncate(200)
        note("image_failed", "The shop could not process #{failed.size} of the product's #{total} images#{" (#{reasons})" if reasons.present?}: look at its media in the shop. An image is not sent a second time.")
      end
      waiting = @state.media_waiting
      note("images_processing", "The shop is still processing #{waiting.size} of the product's #{total} images: read the shop again in a moment.") if waiting.any?
      # The gallery of a product the shop had before is the shop's own. One
      # the import created has the images the import sent, or a person
      # changed it since, or an image was left out after it was written.
      keep("media", "#{total} images", "#{@plan.media.size} approved images") if @plan.target["origin"] == "created" && total != @plan.media.size
    end

    def translations
      @plan.translations.each do |translation|
        locale = translation["locale"]
        # A language that was not read is not a language without texts.
        have = @state.translations[locale] or next

        # The shop's title in the other language, not the prepared one: the
        # translation belongs to the title the product has.
        title = Imports::Title.localize(@state.title, locale)
        add("translation.#{locale}.title", @state.id, title, title) if have["title"].blank? && title != @state.title
        if have["body_html"].blank?
          # The prepared text of that language. It describes the same
          # product and is not a translation of the shop's own description.
          add("translation.#{locale}.body_html", @state.id, translation["descriptionHtml"], "#{translation['descriptionHtml'].size} characters, the prepared text")
        end
        @state.options.each do |option|
          name = ProductPlan::OPTION_NAMES.dig(locale, option["name"])
          next if name.nil? || name == option["name"] || have.dig("options", option["name"]).present?

          add("translation.#{locale}.option", option["id"], name, "#{option['name']}: #{name}")
        end
      end
    end

    def publications
      @plan.publications.reject { |channel| @state.publications.include?(channel["id"]) }.each do |channel|
        add("publication", channel["id"], channel["id"], channel["name"])
      end
    end

    def selling_plan
      group = @plan.selling_plan or return
      return if @state.selling_plan_groups.any? { |row| row["id"] == group["id"] }
      return if group["via"].nil?

      add("selling_plan", group["id"], group.slice("id", "name", "via"), "#{group['name']} (through #{group['via'] == 'seal' ? "Seal's API" : 'Shopify'})")
    end
  end
end
