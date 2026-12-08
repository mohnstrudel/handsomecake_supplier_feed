module Shopify
  # A plan as text for a terminal, and as a file.
  module PlanReport
    DIRECTORY = "tmp/shopify".freeze

    module_function

    def text(plan, prepared)
      lines = [ "Prepared product #{prepared.id}#{" (supplier product #{prepared.supplier_product.id})" if prepared.supplier_product}: " \
                "#{plan.blocked? ? 'NOT ready for the shop' : 'ready for the shop as a draft'}" ]
      lines.concat(product_lines(plan)) if plan.product
      lines << "  Stands in the way:" if plan.blockers.any?
      plan.blockers.each { |problem| lines << "    #{problem.code}: #{problem.detail}" }
      lines << "  Notes:" if plan.notes.any?
      plan.notes.each { |problem| lines << "    #{problem.code}: #{problem.detail}" }
      lines.join("\n")
    end

    def product_lines(plan)
      product = plan.product
      lines = [
        "  Title:        #{product['title'] || '(none)'}",
        "  Vendor:       #{product['vendor'] || '(none)'}",
        "  Type:         #{product['productType'] || '(open)'}   tags: #{product['tags'].join(', ')}   template: #{product['templateSuffix']}   status: #{product['status']}",
        "  Description:  #{product['descriptionHtml'].to_s.gsub(/\s+/, ' ').truncate(110)} (#{product['descriptionHtml'].to_s.size} characters)"
      ]
      options = plan.variants.first.to_h["options"].to_h.keys
      lines << "  Variants (#{plan.variants.size}#{options.any? ? ", options: #{options.join(', ')}" : ', no options'}):"
      plan.variants.each do |variant|
        lines << "    #{(variant['sku'] || '(no SKU)').ljust(52)} #{(variant['price'] || '-').rjust(9)} EUR  cost #{(variant['cost'] || '-').rjust(8)}  " \
                 "#{variant['options'].values.join(' / ').presence || 'default'}  stock #{variant['quantity']}#{" at #{plan.stock_location['name']}" if plan.stock_location}"
      end
      lines << "  Metafields (#{plan.metafields.size}):"
      plan.metafields.each { |field| lines << "    #{"#{field['namespace']}.#{field['key']}".ljust(30)} #{field['shows']}" }
      lines << "  Images:       #{plan.media.size} approved"
      plan.translations.each { |translation| lines << "  Translation #{translation['locale']}: #{translation['title']} (description #{translation['descriptionHtml'].size} characters)" }
      lines << "  Sales channels (#{plan.publications.size}): #{plan.publications.map { |channel| channel['name'] }.join(', ')}"
      if (group = plan.selling_plan)
        lines << "  Selling plan: #{group['name']} (#{group['assignable'] ? 'this app can assign it' : "of #{group['app'] || 'another app'}, not assignable by this app"})"
      end
      lines
    end

    def write(plans, directory: Rails.root.join(DIRECTORY), now: Time.current)
      FileUtils.mkdir_p(directory)
      path = Pathname(directory).join("plan-#{now.utc.strftime('%Y%m%d-%H%M%S')}.json")
      File.write(path, JSON.pretty_generate({ "generated_at" => now.utc.iso8601, "read_only" => true, "plans" => plans.map(&:as_json) }))
      path
    end
  end
end
