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
    def verdict(push)
      return ACTIVATED if push.activation? && push.done? && push.steps.any?
      return VERDICTS.fetch(push.status) unless push.steps.empty?
      return push.activation? ? NOTHING_TO_ACTIVATE : NOTHING_MISSING if push.planned?
      return WAS_ACTIVE if push.done? && push.activation?

      VERDICTS.fetch(push.status)
    end

    # What a step sends, in a line.
    def summary(entry)
      variables = entry["variables"].to_h
      case entry["name"]
      when "create_entry" then "#{variables.dig('metaobject', 'type')} \"#{variables.dig('metaobject', 'fields', 0, 'value')}\""
      when "create_product"
        input = variables["input"].to_h
        variants = Array(input["variants"]).map { |variant| "#{variant['sku']} #{variant['price']} EUR, stock #{variant.dig('inventoryQuantities', 0, 'quantity')}" }
        "\"#{input['title']}\" as #{input['status']}; #{variants.join(' | ')}; #{Array(input['metafields']).size} metafields"
      when "images" then "#{Array(variables['media']).size} images#{", #{(variables['product'].to_h.keys - [ 'id' ]).join(', ')}" if variables['product'].to_h.size > 1}"
      when "product_fields" then (variables["product"].to_h.keys - [ "id" ]).join(", ")
      when "variants" then Array(variables["variants"]).map { |variant| variant["inventoryItem"].to_h.map { |key, value| "#{key} #{value}" }.join(", ") }.join(" | ")
      when "metafields" then Array(variables["metafields"]).map { |field| field["key"] }.join(", ")
      when "translations" then Array(variables["translations"]).map { |translation| "#{translation['locale']}.#{translation['key']}" }.join(", ")
      when "sales_channels" then "#{Array(variables['input']).size} channels"
      when "selling_plan" then entry["result"] || ("rule #{variables['rule']}" if variables["rule"])
      when "activate" then "status #{variables.dig('product', 'status')}: the draft becomes visible to customers"
      end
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
