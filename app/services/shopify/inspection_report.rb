module Shopify
  # The result of Shopify::Inspection as a file and as a summary for the
  # terminal. The file holds everything that was read; it contains shop
  # configuration, no credentials. It is written under tmp/, which is not
  # part of the repository.
  module InspectionReport
    DIRECTORY = Rails.root.join("tmp/shopify")
    LINE = 110

    module_function

    def write(report, directory: DIRECTORY)
      FileUtils.mkdir_p(directory)
      stamp = Time.iso8601(report.fetch("generated_at")).strftime("%Y%m%d-%H%M%S")
      path = Pathname(directory).join("inspection-#{stamp}.json")
      File.write(path, JSON.pretty_generate(report))
      path
    end

    # references: IDs the owner knows from elsewhere (a number or a whole
    # gid). The summary then says what they are in this shop, if anything.
    def summary(report, references: [])
      sections = report.fetch("sections")
      lines = [ "Shopify inspection of #{report['shop_domain']} (API #{report['api_version']}, #{report['queries']} queries, nothing was changed)", "" ]
      lines.concat(shop(sections["shop"]))
      lines.concat(scopes(sections["access_scopes"]))
      lines.concat(listing("Locations", sections["locations"]) { |location| "#{location['name']}#{' (inactive)' unless location['isActive']}#{' (fulfilment service)' if location['isFulfillmentService']}  #{location['id']}" })
      lines.concat(listing("Sales channels", sections["publications"]) { |publication| "#{publication.dig('catalog', 'title') || '(no catalog)'}  #{publication['id']}" })
      lines.concat(listing("Languages", sections["locales"]) { |locale| "#{locale['locale']} #{locale['name']}#{' (primary)' if locale['primary']}#{' (not published)' unless locale['published']}" })
      lines.concat(definitions("Product metafields", sections["product_metafields"]))
      lines.concat(definitions("Variant metafields", sections["variant_metafields"]))
      lines.concat(metaobjects(sections["metaobject_definitions"], sections["metaobjects"]))
      lines.concat(selling_plans(sections["selling_plan_groups"]))
      lines.concat(overview(sections["products_overview"]))
      lines.concat(sample(sections["product_sample"]))
      lines.concat(found(report, references))
      lines.join("\n")
    end

    # Where an ID occurs in what was read:
    # { "76340855113" => [ { "id" => "gid://shopify/Location/76340855113", "label" => "In Production", "section" => "locations", "as" => "id" } ] }
    def find(report, references)
      wanted = Array(references).map { |reference| reference.to_s.strip }.select { |reference| reference.match?(%r{\A(gid://shopify/\w+/)?\d+\z}) }.uniq
      hits = wanted.index_with { [] }
      report.fetch("sections").each do |name, section|
        walk(section) do |node, key, value|
          wanted.each do |reference|
            next unless value == reference || value.end_with?("/#{reference}")

            hits[reference] << { "id" => value, "label" => (label(node) if key == "id"), "section" => name, "as" => key }
          end
        end
      end
      hits.transform_values { |list| list.uniq.sort_by { |hit| hit["as"] == "id" ? 0 : 1 } }
    end

    def found(report, references)
      hits = find(report, references)
      return [] if hits.empty?

      rows = hits.flat_map do |reference, list|
        next [ "  #{reference}: not among what was read" ] if list.empty?

        list.first(5).map do |hit|
          what = hit["as"] == "id" ? "#{hit['label'].inspect if hit['label']} (#{hit['section']})" : "referenced as #{hit['as']} (#{hit['section']})"
          "  #{[ reference, hit['id'] ].uniq.join(': ')}  #{what}".truncate(LINE * 2)
        end
      end
      [ "Looked for:", *rows, "" ]
    end

    # Every string in a part of the report, with the object it belongs to.
    def walk(node, &block)
      case node
      when Hash
        node.each { |key, value| value.is_a?(String) ? block.call(node, key, value) : walk(value, &block) }
      when Array
        node.each { |item| walk(item, &block) }
      end
    end

    def label(node) = node["name"] || node["displayName"] || node["title"] || node.dig("catalog", "title") || node["handle"]

    def shop(section)
      return failed("Shop", section) unless section["ok"]

      data = section["data"].to_h
      [ "Shop: #{data['name']} (#{data['myshopifyDomain']}), #{data['currencyCode']}, #{data['ianaTimezone']}, plan #{data.dig('plan', 'publicDisplayName')}", "" ]
    end

    def scopes(section)
      return failed("Access scopes", section) unless section["ok"]

      data = section["data"]
      lines = [ "Access scopes granted: #{data['granted'].join(', ').presence || 'none'}" ]
      { "missing_for_inspection" => "Missing for this inspection", "missing_for_import" => "Missing for creating products",
        "missing_optional" => "Missing, optional", "missing_for_stock" => "Missing for keeping the stock" }.each do |key, label|
        lines << "  #{label}: #{data[key].join(', ')}" if data[key].any?
      end
      lines << ""
    end

    def listing(title, section)
      return failed(title, section) unless section["ok"]

      [ "#{title} (#{section['data'].size}):", *section["data"].map { |item| "  #{yield(item)}".truncate(LINE) }, "" ]
    end

    def definitions(title, section)
      return failed(title, section) unless section["ok"]

      items = section.dig("data", "items")
      rows = items.sort_by { |item| [ item["namespace"].to_s, item["key"].to_s ] }.map do |item|
        "  #{item['namespace']}.#{item['key']}  #{item.dig('type', 'name')}  \"#{item['name']}\"  used #{item['metafieldsCount']}x".truncate(LINE)
      end
      [ "#{title} (#{items.size}#{', more exist' if section.dig('data', 'truncated')}):", *rows, "" ]
    end

    def metaobjects(definitions, entries)
      return failed("Metaobjects", definitions) unless definitions["ok"]

      items = definitions.dig("data", "items")
      rows = items.sort_by { |item| item["type"].to_s }.flat_map do |item|
        entry = entries.to_h[item["type"]]
        fields = Array(item["fieldDefinitions"]).map { |field| "#{field['key']}:#{field.dig('type', 'name')}" }.join(", ")
        row = [ "  #{item['type']}  \"#{item['name']}\"  #{item['metaobjectsCount']} entries  fields: #{fields}".truncate(LINE) ]
        if entry && !entry["ok"]
          row << "    entries could not be read: #{entry['error']}".truncate(LINE)
        elsif entry
          names = entry.dig("data", "items").map { |object| object["displayName"] }
          row << "    #{names.first(12).join(', ')}#{', …' if names.size > 12}".truncate(LINE) if names.any?
        end
        row
      end
      [ "Metaobject types (#{items.size}):", *rows, "" ]
    end

    def selling_plans(section)
      return failed("Selling plan groups", section) unless section["ok"]

      labels = { "own" => "created by this app", "all_apps" => "of all apps", "requested" => "asked for by ID" }
      rows = section["data"].flat_map do |key, part|
        next [ "  #{labels[key]}: could not be read: #{part['error']}".truncate(LINE) ] unless part["ok"]

        groups = key == "requested" ? [ part.dig("data", "group") ].compact : part["data"].to_a
        next [ "  #{labels[key]}: #{key == 'requested' ? "#{part.dig('data', 'id')} is not visible to this app" : 'none'}" ] if groups.empty?

        [ "  #{labels[key]}:", *groups.flat_map { |group| group_rows(group) } ]
      end
      [ "Selling plan groups:", *rows, "" ]
    end

    # Two lines: the ID and the owning app are what the import needs, and
    # neither may fall victim to the line length.
    def group_rows(group)
      [
        "    #{group['name']} (#{group['merchantCode']})  #{group['id']}".truncate(LINE),
        "      app #{group['appId'] || '?'}, #{group.dig('productsCount', 'count') || '?'} products".truncate(LINE)
      ]
    end

    def overview(section)
      return failed("Products", section) unless section["ok"]

      data = section["data"]
      return [ "Products: not scanned.", "" ] if data["scanned"].to_i.zero? && data["statuses"].nil?

      lines = [ "Products scanned: #{data['scanned']}#{' (more exist)' if data['truncated']}" ]
      { "statuses" => "Status", "product_types" => "Product types", "template_suffixes" => "Templates", "tags" => "Most used tags" }.each do |key, label|
        values = data[key].to_h.first(15).map { |value, count| "#{value} (#{count})" }.join(", ")
        lines << "  #{label}: #{values}".truncate(LINE * 3)
      end
      lines << "  Vendors: #{data['vendors'].to_h.size}#{'+' if data['vendors'].to_h.size >= 60} different"
      lines << ""
    end

    def sample(section)
      return failed("Sample products", section) unless section["ok"]

      products = section.dig("data", "products").to_a
      origin = section.dig("data", "query") ? "matching \"#{section.dig('data', 'query')}\"" : "the newest"
      rows = products.flat_map do |product|
        details = product["details"].to_h
        category = details.dig("category", "data", "fullName")
        plans = details.dig("selling_plan_groups", "data", "sellingPlanGroups", "nodes").to_a.map { |group| group["name"] }
        [
          "  #{product['title']}".truncate(LINE),
          "    #{product['status']}, type \"#{product['productType']}\", template #{product['templateSuffix'] || '(default)'}, " \
          "#{product.dig('variantsCount', 'count')} variants, #{product.dig('mediaCount', 'count')} media, #{product.dig('metafields', 'nodes').to_a.size} metafields",
          "    category: #{category || '(none or not readable)'}".truncate(LINE),
          "    selling plans: #{plans.join(', ').presence || '(none or not readable)'}".truncate(LINE)
        ]
      end
      [ "Sample products (#{products.size}, #{origin}):", *rows, "" ]
    end

    def failed(title, section) = [ "#{title}: could not be read: #{section['error']}".truncate(LINE * 2), "" ]
  end
end
