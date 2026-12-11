module Stock
  # Which variant of the shop each prepared variant is (shop_variants), and
  # for a variant the import created, the starting stock it was given
  # (stock_entries). Nothing here asks the shop: the callers hand in what
  # the shop answered or what was read.
  #
  # * A product the import creates: the creating call's answer names the
  #   variants it made with the SKUs that were sent. Their rows and the
  #   starting stock are written right after the shop accepted the call
  #   (Mapping.created!). From then on the import manages their stock.
  # * A product the import created before these rows were kept, or whose
  #   answer named no variants: the variants are paired from a reading of
  #   the shop's product (Shopify::Completion pairs only what is
  #   unambiguous), and the starting stock is what the creating push
  #   recorded that it sent (shop_pushes.steps): for the variant with the
  #   SKU it sent, or, where the import itself replaced that SKU since
  #   (REPLACE_OWN_SKUS, owner, 2026-12-09: a written step names the
  #   variant), for the variant with the option values it sent. A variant
  #   none of this identifies is recorded, and not managed: nothing is
  #   guessed (Mapping.from_reading!). It is looked at again with every
  #   reading, so that it is managed once it can be identified.
  # * A product the shop had: paired the same way, and observed only, until
  #   a person takes its stock over (Imports::Decisions#take_over_stock).
  module Mapping
    # What the creating call sent: one entry per variant ({ "sku", "options"
    # => { option name => value }, "quantity", "location" }); the variants
    # of the shop's product whose SKU the import wrote later (renamed); the
    # run that sent it, who confirmed it and when.
    Creation = Data.define(:variants, :renamed, :run_id, :by, :at, :push_id) do
      # The entry for a variant of the shop: the one with its SKU, or, for a
      # variant whose SKU the import replaced, the one with its option
      # values. A product's variants never share their option values, and
      # the import never changes them.
      def sent_for(id, sku, options)
        same = variants.select { |entry| sku.present? && entry["sku"].to_s.casecmp?(sku) }
        return (same.first if same.one?) if same.any?
        return nil unless renamed.include?(id) && options.present?

        same = variants.select { |entry| entry["options"] == options }
        same.first if same.one?
      end
    end

    module_function

    # Right after the shop accepted the creating call. answered: the
    # variants the answer names ({ "id", "sku", "inventoryItem" => { "id" } }).
    def created!(prepared, link, plan, answered, run_id:, by:, now: Time.current)
      location = plan.stock_location&.dig("id") or return []

      keys = prepared.variants.index_by(&:variant_key)
      ShopVariant.transaction do
        plan.variants.filter_map do |row|
          node = sole(answered, row["sku"]) or next
          variant = keys[row["key"]] or next
          record!(link, variant, node["id"], node.dig("inventoryItem", "id"), row["sku"], "created",
                  Creation.new(variants: [ { "sku" => row["sku"], "quantity" => row["quantity"], "location" => location } ], renamed: [], run_id: run_id, by: by, at: now, push_id: nil))
        end
      end
    end

    # Rows for the planned variants of a linked product that have none yet,
    # from a reading of the shop's product. pairs: plan key => shop variant
    # ID (Shopify::Completion::Result#variants). creation: what the
    # creating call sent, for a product the import created (creation_of).
    def from_reading!(prepared, plan, state, pairs, creation: nil)
      link = prepared.shop_product or return []
      return [] if state.nil?

      keys = prepared.variants.index_by(&:variant_key)
      known = link.shop_variants.index_by(&:prepared_variant_id)
      creation ||= creation_of(prepared, link) if link.created?
      ShopVariant.transaction do
        plan.variants.filter_map do |row|
          variant = keys[row["key"]] or next
          next adopt!(known[variant.id], state, creation) if known.key?(variant.id)

          node = state.variants.detect { |found| found["id"] == pairs[row["key"]] } or next
          next unless node["inventory_item_id"].to_s.match?(ShopVariant::ITEM)
          # A variant of the shop is one prepared variant's, never two.
          next if ShopVariant.where(shopify_variant_id: node["id"]).or(ShopVariant.where(inventory_item_id: node["inventory_item_id"])).exists?

          record!(link, variant, node["id"], node["inventory_item_id"], node["sku"], link.created? ? "created" : "paired", link.created? ? creation : nil, node["options"].to_h)
        end
      end
    end

    # A variant the import created that was recorded without its starting
    # stock, and that the creating call's record identifies now.
    def adopt!(shop_variant, state, creation)
      return nil if creation.nil? || shop_variant.basis != "created" || shop_variant.managed? || shop_variant.stock_entries.exists?

      node = state.variants.detect { |found| found["id"] == shop_variant.shopify_variant_id } or return nil
      sent = creation.sent_for(node["id"], node["sku"], node["options"].to_h)
      return nil unless manageable?(sent)

      manage!(shop_variant, sent, creation)
      EventLog.info("stock.variant_mapped", prepared_variant: shop_variant.prepared_variant_id, shop_variant: shop_variant.shopify_variant_id, basis: "created", managed: true)
      shop_variant
    end

    # What the push that created the product sent, as it recorded it: the
    # written push of action "create" for this product whose creating step
    # the shop accepted. nil when there is none.
    def creation_of(prepared, link)
      push = prepared.shop_pushes.written.where(action: "create", shopify_product_id: link.shopify_product_id).order(:id).detect do |candidate|
        candidate.steps.any? { |step| step["name"] == "create_product" && step["status"] == "ok" }
      end or return nil

      step = push.steps.detect { |entry| entry["name"] == "create_product" && entry["status"] == "ok" }
      renamed = ShopPush.written.where(shopify_product_id: link.shopify_product_id).flat_map(&:variants_given_skus).uniq
      Creation.new(variants: sent_variants(step.dig("variables", "input", "variants")), renamed: renamed,
                   run_id: push.run_id, by: push.started_by, at: push.finished_at, push_id: push.id)
    end

    # The variants a creating call's recorded input sent, with their stock.
    def sent_variants(inputs)
      Array(inputs).filter_map do |input|
        stock = Array(input["inventoryQuantities"]).select { |quantity| quantity["name"] == "available" }
        next unless stock.one?

        options = Array(input["optionValues"]).to_h { |value| [ value["optionName"].to_s, value["name"].to_s ] }
        { "sku" => input["sku"].to_s, "options" => options, "quantity" => stock.first["quantity"], "location" => stock.first["locationId"] }
      end
    end

    def record!(link, variant, id, item, sku, basis, creation, options = {})
      sent = creation&.sent_for(id, sku, options)
      shop_variant = link.shop_variants.create!(prepared_variant: variant, shopify_variant_id: id, inventory_item_id: item, basis: basis, sku: sku)
      managed = manageable?(sent)
      manage!(shop_variant, sent, creation) if managed
      EventLog.info("stock.variant_mapped", prepared_variant: variant.id, shop_variant: id, basis: basis, managed: managed)
      shop_variant
    end

    def manageable?(sent) = sent.present? && sent["quantity"].is_a?(Integer) && sent["location"].to_s.match?(%r{\Agid://shopify/Location/\d+\z})

    # From the creation on, with the starting stock it was given.
    def manage!(shop_variant, sent, creation)
      shop_variant.update!(location_id: sent["location"], managed_since: creation.at, managed_by: creation.by, purchases_count_from: FeedSettings.business_day(creation.at))
      shop_variant.stock_entries.create!(
        reason: "starting_stock", quantity_before: 0, quantity_after: sent["quantity"], change: sent["quantity"], location_id: sent["location"],
        run_id: creation.run_id, recorded_by: creation.by, details: creation.push_id ? { "from_push" => creation.push_id } : {}, created_at: creation.at
      )
    end

    def sole(nodes, sku)
      return nil if sku.blank?

      found = Array(nodes).select { |node| node["sku"].present? && node["sku"].casecmp?(sku) && node["id"].to_s.match?(ShopVariant::ID) && node.dig("inventoryItem", "id").to_s.match?(ShopVariant::ITEM) }
      found.first if found.one?
    end
  end
end
