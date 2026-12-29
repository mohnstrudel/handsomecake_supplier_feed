module Shopify
  # A push as text for a terminal, and as a file with everything that was,
  # or would be, sent.
  module PushReport
    DIRECTORY = "tmp/shopify".freeze
    VERDICTS = {
      "blocked" => "NOT sent: something stands in the way",
      "planned" => "DRY RUN, nothing was sent",
      "done" => "written and read back: nothing is missing",
      "incomplete" => "written, and the shop's product still lacks something",
      "failed" => "a step failed; what was written before it stays"
    }.freeze
    NOTHING_MISSING = "DRY RUN, nothing was sent: the shop's product lacks nothing".freeze
    NOTHING_TO_ACTIVATE = "DRY RUN, nothing was sent: there is nothing to activate".freeze
    ACTIVATED = "activated and read back: the shop's product is active".freeze
    # A write that had nothing to send, where "written" would say too much.
    WAS_ACTIVE = "nothing was sent: the shop's product is active already".freeze
    NOTHING_TO_MAINTAIN = "DRY RUN, nothing was sent: the stock is what the stock rule wants, and nothing else is due".freeze
    # A maintenance run sends what is due; it does not make a product complete.
    MAINTENANCE = {
      "done" => "written and read back: the shop has what the run wrote",
      "incomplete" => "not everything was written, or the shop does not show it: check again",
      "nothing" => "nothing was sent: the stock is what the stock rule wants, and nothing else is due"
    }.freeze

    module_function

    def text(push, prepared)
      target = push.shopify_product_id ? " #{push.shopify_product_id}" : ""
      verdict = verdict(push)
      lines = [ "Prepared product #{prepared.id}#{" (supplier product #{prepared.supplier_product.id})" if prepared.supplier_product}: " \
                "#{verdict}#{" (#{push.action}#{target})" if push.action}" ]
      push.steps.each do |entry|
        lines << "  #{entry['status'].ljust(8)} #{entry['name'].ljust(15)} #{[ entry['operation'], summary(entry) ].compact.join(': ')}".rstrip
        Array(entry["errors"]).each { |error| lines << "           #{[ Array(error['field']).join('.').presence, error['message'] ].compact.join(': ')}" }
      end
      blockers, notes = push.problems.partition { |problem| problem["blocks"] }
      lines << "  Stands in the way:" if blockers.any?
      blockers.each { |problem| lines << "    #{problem['code']}: #{problem['detail']}" }
      lines << "  Notes:" if notes.any?
      notes.each { |problem| lines << "    #{problem['code']}: #{problem['detail']}" }
      lines.join("\n")
    end

    # A run without a step found nothing to add, or nothing to activate.
    # The readings before the plan (ShopPush::READINGS) are no such step.
    def verdict(push)
      return maintenance_verdict(push) if push.maintenance?

      steps = push.steps_after_readings
      return ACTIVATED if push.activation? && push.done? && steps.any?
      return VERDICTS.fetch(push.status) unless steps.empty?
      return NOTHING_TO_MAINTAIN if push.planned? && push.maintenance?
      return push.activation? ? NOTHING_TO_ACTIVATE : NOTHING_MISSING if push.planned?
      return WAS_ACTIVE if push.done? && push.activation?

      VERDICTS.fetch(push.status)
    end

    def maintenance_verdict(push)
      return NOTHING_TO_MAINTAIN if push.planned? && push.steps_after_readings.empty?
      return MAINTENANCE.fetch("nothing") if push.done? && push.steps_after_readings.empty?

      MAINTENANCE.fetch(push.status) { VERDICTS.fetch(push.status) }
    end

    # What a step sends, in a line.
    def summary(entry)
      variables = entry["variables"].to_h
      case entry["name"]
      when ListingReading::STEP
        listings = Array(entry.dig("about", "listings"))
        "#{listings.count { |listing| listing['outcome'] == 'read' }} of #{listings.size} read again (listing #{listings.map { |listing| listing['id'] }.join(', ')})"
      when ReferenceReading::STEP then reference_reading(entry["about"].to_h)
      when Catalogue::STEP then "not read completely"
      when "create_entry" then "#{variables.dig('metaobject', 'type')} \"#{variables.dig('metaobject', 'fields', 0, 'value')}\""
      when "create_product"
        input = variables["input"].to_h
        variants = Array(input["variants"]).map { |variant| "#{variant['sku']} #{variant['price']} EUR, stock #{variant.dig('inventoryQuantities', 0, 'quantity')}" }
        "\"#{input['title']}\" as #{input['status']}; #{variants.join(' | ')}; #{Array(input['metafields']).size} metafields; #{filed_as(entry)}"
      when "images" then "#{Array(variables['media']).size} images#{", #{(variables['product'].to_h.keys - [ 'id' ]).join(', ')}" if variables['product'].to_h.size > 1}"
      when "product_fields" then (variables["product"].to_h.keys - [ "id" ]).join(", ")
      when "variants" then Array(variables["variants"]).map { |variant| variant["inventoryItem"].to_h.map { |key, value| "#{key} #{value}" }.join(", ") }.join(" | ")
      when "metafields" then Array(variables["metafields"]).map { |field| field["key"] }.join(", ")
      when "translations" then Array(variables["translations"]).map { |translation| "#{translation['locale']}.#{translation['key']}" }.join(", ")
      when ReleasedLines::STEP, ReleasedLines::TRANSLATIONS_STEP
        "#{entry.dig('about', 'added').to_h.map { |language, lines| "#{language}: #{lines.map { |label, text| "#{label}: #{text}" }.join(' | ')}" }.join('; ')}, behind the description the shop has"
      when "sales_channels" then "#{Array(variables['input']).size} channels"
      when "selling_plan" then entry["result"] || ("rule #{variables['rule']}" if variables["rule"])
      when "activate" then "status #{variables.dig('product', 'status')}: the draft becomes visible to customers"
      when "stock" then "#{entry.dig('about', 'sku')}: #{entry.dig('about', 'from')} -> #{entry.dig('about', 'to')} (#{entry.dig('about', 'rule')})"
      when "prices"
        Array(entry.dig("about", "variants")).map do |variant|
          [
            variant["sku"], ("price #{variant['price']}" if variant["price"]),
            ("compare-at price #{variant['compareAtPrice'] || 'removed'}" if variant.key?("compareAtPrice")),
            ("cost #{variant.dig('inventoryItem', 'cost')}" if variant["inventoryItem"]), discount_words(variant["discount"])
          ].compact.join(" ")
        end.join(" | ")
      when "warehouse_location" then "#{entry.dig('about', 'shows')} (the shop had #{entry.dig('about', 'had') || entry.dig('about', 'from') || 'none'})#{', because the goods are in stock at the supplier' if entry.dig('about', 'rule') == 'goods_arrived'}"
      end
    end

    # What a discount does to a variant's price (Shopify::Maintenance), in
    # words: "(the discount of 50.00 off 1520.00 starts, last day 2026-12-31)".
    def discount_words(discount)
      return nil if discount.blank?

      off = discount["change"] == "ends" ? "" : " off #{discount['regular']}"
      last_day = discount["last_day"] && discount["change"] != "ends" ? ", last day #{discount['last_day']}" : ""
      "(the discount of #{discount['amount']}#{off} #{discount['change']}#{last_day})"
    end

    # The product type and Shopify's standard category the creating call
    # gives a new product: the category by the full name the push recorded
    # with the step, by its ID where it recorded none.
    def filed_as(entry)
      input = entry.dig("variables", "input").to_h
      "type #{input['productType'] || '(none)'}, category #{entry.dig('about', 'category') || input['category'] || '(none)'}"
    end

    # The reading of the shop's references a run made before its plan:
    # when, and how many of each kind (an entry of any type is an entry).
    def reference_reading(about)
      before = "the reading before: #{about['before'] || 'none'}"
      return "not read again (#{about['outcome']}); #{before}" unless about["read_at"]

      kinds = about["counts"].to_h.each_with_object(Hash.new(0)) { |(kind, count), sums| sums[kind.split(":").first] += count }
      "read again at #{about['read_at']}, #{kinds.values.sum} rows#{" (#{kinds.sort.map { |kind, count| "#{kind} #{count}" }.join(', ')})" if kinds.any?}; #{before}"
    end

    def write(pushes, directory: Rails.root.join(DIRECTORY), now: Time.current)
      FileUtils.mkdir_p(directory)
      path = Pathname(directory).join("push-#{now.utc.strftime('%Y%m%d-%H%M%S')}.json")
      rows = pushes.map { |push| push.as_json(only: %w[id prepared_product_id action dry_run status started_by shopify_product_id product_status steps problems finished_at]) }
      File.write(path, JSON.pretty_generate({ "generated_at" => now.utc.iso8601, "pushes" => rows }))
      path
    end
  end
end
