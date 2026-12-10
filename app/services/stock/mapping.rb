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
  #   recorded that it sent (shop_pushes.steps). A variant the creating
  #   push sent no quantity for is recorded, and not managed: nothing is
  #   guessed (Mapping.from_reading!).
  # * A product the shop had: paired the same way, and observed only, until
  #   a person takes its stock over (Imports::Decisions#take_over_stock).
  module Mapping
    # What the creating call sent: { SKU in lower case => { "quantity", "location" } },
    # the run that sent it, who confirmed it and when.
    Creation = Data.define(:variants, :run_id, :by, :at, :push_id)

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
                  Creation.new(variants: { row["sku"].downcase => { "quantity" => row["quantity"], "location" => location } }, run_id: run_id, by: by, at: now, push_id: nil))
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
      known = link.shop_variants.pluck(:prepared_variant_id)
      creation ||= creation_of(prepared, link) if link.created?
      ShopVariant.transaction do
        plan.variants.filter_map do |row|
          variant = keys[row["key"]] or next
          next if known.include?(variant.id)

          node = state.variants.detect { |found| found["id"] == pairs[row["key"]] } or next
          next unless node["inventory_item_id"].to_s.match?(ShopVariant::ITEM)
          # A variant of the shop is one prepared variant's, never two.
          next if ShopVariant.where(shopify_variant_id: node["id"]).or(ShopVariant.where(inventory_item_id: node["inventory_item_id"])).exists?

          record!(link, variant, node["id"], node["inventory_item_id"], node["sku"], link.created? ? "created" : "paired", link.created? ? creation : nil)
        end
      end
    end

    # What the push that created the product sent, as it recorded it: the
    # written push of action "create" for this product whose creating step
    # the shop accepted. nil when there is none.
    def creation_of(prepared, link)
      push = prepared.shop_pushes.written.where(action: "create", shopify_product_id: link.shopify_product_id).order(:id).detect do |candidate|
        candidate.steps.any? { |step| step["name"] == "create_product" && step["status"] == "ok" }
      end or return nil

      step = push.steps.detect { |entry| entry["name"] == "create_product" && entry["status"] == "ok" }
      sent = Array(step.dig("variables", "input", "variants")).each_with_object({}) do |input, map|
        stock = Array(input["inventoryQuantities"]).select { |quantity| quantity["name"] == "available" }
        next unless input["sku"].present? && stock.one?

        map[input["sku"].downcase] = { "quantity" => stock.first["quantity"], "location" => stock.first["locationId"] }
      end
      Creation.new(variants: sent, run_id: push.run_id, by: push.started_by, at: push.finished_at, push_id: push.id)
    end

    def record!(link, variant, id, item, sku, basis, creation)
      sent = creation && sku.present? ? creation.variants[sku.downcase] : nil
      managed = sent && sent["quantity"].is_a?(Integer) && sent["location"].to_s.match?(%r{\Agid://shopify/Location/\d+\z})
      shop_variant = link.shop_variants.create!(
        prepared_variant: variant, shopify_variant_id: id, inventory_item_id: item, basis: basis, sku: sku,
        location_id: (sent["location"] if managed), managed_since: (creation.at if managed), managed_by: (creation.by if managed),
        purchases_count_from: (creation.at.to_date if managed)
      )
      if managed
        shop_variant.stock_entries.create!(
          reason: "starting_stock", quantity_before: 0, quantity_after: sent["quantity"], change: sent["quantity"], location_id: sent["location"],
          run_id: creation.run_id, recorded_by: creation.by, details: creation.push_id ? { "from_push" => creation.push_id } : {}, created_at: creation.at
        )
      end
      EventLog.info("stock.variant_mapped", prepared_variant: variant.id, shop_variant: id, basis: basis, managed: managed.present?)
      shop_variant
    end

    def sole(nodes, sku)
      return nil if sku.blank?

      found = Array(nodes).select { |node| node["sku"].present? && node["sku"].casecmp?(sku) && node["id"].to_s.match?(ShopVariant::ID) && node.dig("inventoryItem", "id").to_s.match?(ShopVariant::ITEM) }
      found.first if found.one?
    end
  end
end
