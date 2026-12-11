module Shopify
  # A plan as text for a terminal, and as a file.
  module PlanReport
    DIRECTORY = "tmp/shopify".freeze

    module_function

    # completion: what the shop's product lacks, for a plan with a target
    # whose state was read.
    def text(plan, prepared, completion: nil)
      lines = [ "Prepared product #{prepared.id}#{" (supplier product #{prepared.supplier_product.id})" if prepared.supplier_product}: #{verdict(plan, completion)}" ]
      if plan.target
        lines.concat(target_lines(plan, completion))
      elsif plan.product
        lines.concat(product_lines(plan))
      end
      problems = plan.problems + completion&.problems.to_a
      lines << "  Stands in the way:" if problems.any?(&:blocks)
      problems.select(&:blocks).each { |problem| lines << "    #{problem.code}: #{problem.detail}" }
      lines << "  Notes:" if problems.any? { |problem| !problem.blocks }
      problems.reject(&:blocks).each { |problem| lines << "    #{problem.code}: #{problem.detail}" }
      lines.join("\n")
    end

    def verdict(plan, completion)
      if plan.blocked? || completion&.blocked? then "NOT ready for the shop"
      elsif plan.target.nil? then "ready for the shop as a draft"
      elsif completion.nil? then "the shop has it; what it lacks was not looked at"
      elsif completion.nothing_missing? then "the shop has it, and nothing is missing"
      else "the shop has it; #{completion.additions.size} #{'thing'.pluralize(completion.additions.size)} would be added"
      end
    end

    def target_lines(plan, completion)
      target = plan.target
      origin = target["origin"] == "created" ? "created by the import" : "the shop had it#{" (recognised by: #{target['basis']})" if target['basis']}"
      lines = [ "  In the shop:  #{target['id']} \"#{completion&.title || target['title']}\"#{" (#{completion.status.downcase})" if completion&.status}, #{origin}" ]
      return lines unless completion

      lines << "  Would be added (#{completion.additions.size}):" if completion.additions.any?
      completion.additions.each { |addition| lines << "    #{addition.field.ljust(30)} #{addition.shows.gsub(/\s+/, ' ').truncate(110)}" }
      lines << "  Left as the shop has it (#{completion.kept.size}):" if completion.kept.any?
      completion.kept.each { |kept| lines << "    #{kept.field.ljust(30)} shop: #{kept.shop.truncate(70)}   prepared: #{kept.plan.truncate(70)}" }
      lines
    end

    def product_lines(plan)
      product = plan.product
      lines = [
        "  Title:        #{product['title'] || '(none)'}",
        "  Vendor:       #{product['vendor'] || '(none)'}",
        "  Type:         #{product['productType'] || '(open)'}   tags: #{product['tags'].join(', ')}   template: #{product['templateSuffix']}   status: #{product['status']}",
        "  Category:     #{product.dig('category', 'fullName') || '(none)'} (Shopify's standard category)",
        "  Description:  #{product['descriptionHtml'].to_s.gsub(/\s+/, ' ').truncate(110)} (#{product['descriptionHtml'].to_s.size} characters)"
      ]
      options = plan.variants.first.to_h["options"].to_h.keys
      lines << "  Variants (#{plan.variants.size}#{options.any? ? ", options: #{options.join(', ')}" : ', no options'}):"
      plan.variants.each do |variant|
        lines << "    #{(variant['sku'] || '(no SKU)').ljust(52)} #{(variant['price'] || '-').rjust(9)} EUR  cost #{(variant['cost'] || '-').rjust(8)}  " \
                 "#{variant['options'].values.join(' / ').presence || 'default'}  #{stock(plan, variant)}"
      end
      lines << "  Metafields (#{plan.metafields.size}):"
      plan.metafields.each { |field| lines << "    #{"#{field['namespace']}.#{field['key']}".ljust(30)} #{field['shows']}" }
      lines << "  Images:       #{plan.media.size} approved"
      plan.translations.each { |translation| lines << "  Translation #{translation['locale']}: #{translation['title']} (description #{translation['descriptionHtml'].size} characters)" }
      lines << "  Sales channels (#{plan.publications.size}): #{plan.publications.map { |channel| channel['name'] }.join(', ')}"
      if (group = plan.selling_plan)
        how = { "shopify" => "this app can assign it", "seal" => "of #{group['app']}, assigned through Seal's API" }[group["via"]]
        lines << "  Selling plan: #{group['name']} (#{how || "of #{group['app'] || 'another app'}, not assignable by this app"})"
      end
      lines
    end

    # The starting stock of a new product; a product the shop has keeps its own.
    def stock(plan, variant)
      return "stock: the shop's" if plan.target
      return "no starting stock" if variant["quantity"].nil?

      "stock #{variant['quantity']}#{" at #{plan.stock_location['name']}" if plan.stock_location}"
    end

    # completions: { prepared product ID => Completion }
    def write(plans, completions: {}, directory: Rails.root.join(DIRECTORY), now: Time.current)
      FileUtils.mkdir_p(directory)
      path = Pathname(directory).join("plan-#{now.utc.strftime('%Y%m%d-%H%M%S')}.json")
      rows = plans.map { |plan| plan.as_json.merge("action" => plan.action, "completion" => completions[plan.prepared_id]&.as_json) }
      File.write(path, JSON.pretty_generate({ "generated_at" => now.utc.iso8601, "read_only" => true, "plans" => rows }))
      path
    end
  end
end
