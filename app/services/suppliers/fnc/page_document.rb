require "nokogiri"
require "json"
require "bigdecimal"

module Suppliers
  module Fnc
    # Read-only accessors over an FNC (BigCommerce Stencil) product page.
    #
    # Sources, in order of preference: structured page data (specification
    # fields, BCData, JSON-LD, option inputs) and only then free text.
    class PageDocument
      OptionValue = Data.define(:id, :label, :payment_role)
      Option = Data.define(:id, :label, :type, :values) do
        def payment?
          roles = values.filter_map(&:payment_role)
          return false if roles.empty?

          label.match?(/payment|pay\b/i) || (roles.size >= 2 && (roles & %i[full deposit]).any?)
        end

        def scale?
          label.match?(/scale/i) || values.all? { |value| Normalization::Scale.parse(value.label) }
        end
      end

      PAYMENT_ROLE_PATTERNS = {
        full: /full\s*(payment|price|amount)|pay\s*in\s*full|paid\s*in\s*full/i,
        installment: /payment\s*plan|instal?lments?|monthly|layaway/i,
        deposit: /deposit|down\s*payment/i
      }.freeze

      SPEC_LINE = /\A[\s➤►▶•·*\-–—>]*([A-Za-z][A-Za-z0-9 .\/:&+-]{0,40}?)\s*[:：]\s*(\S.*)\z/

      # The heading row of the shipping table: "Region | Scale/Version |
      # Shipping cost range". Region and cost are what make it that table.
      SHIPPING_COLUMNS = { "region" => /\Aregion\z/i, "scale_version" => %r{\Ascale\s*/\s*version\z}i, "cost" => /shipping\s*cost/i }.freeze

      attr_reader :doc, :url

      def initialize(html, url:)
        @doc = Nokogiri::HTML5(html.to_s, max_errors: 0)
        @url = url
      end

      def product_view
        @product_view ||= doc.at_css(".productView[data-product-id], .productView[data-entity-id]")
      end

      def product_page?
        product_view.present? || cart_form_product_id.present?
      end

      # BigCommerce's numeric product ID: stable across title and URL changes.
      def external_id
        [ product_view&.[]("data-entity-id"), product_view&.[]("data-product-id"), cart_form_product_id, bootstrap_product_id ]
          .map { |value| value.to_s.strip }.find { |value| value.match?(/\A\d+\z/) }
      end

      def canonical_url
        doc.at_css("link[rel='canonical']")&.[]("href").presence || meta("og:url")
      end

      def title
        candidates = [
          doc.at_css(".productView-heading .productView-title")&.text,
          json_ld_product&.dig("name"),
          meta("og:title"),
          product_view&.[]("data-name")
        ]
        candidates.filter_map { |value| Normalization::Text.presence(value) }.first
      end

      def meta(name)
        node = doc.at_css("meta[property='#{name}'], meta[name='#{name}']")
        Normalization::Text.presence(node&.[]("content"))
      end

      # Ordered [label, value] pairs from the "Specifications" definition list.
      def custom_fields
        @custom_fields ||= begin
          lists = doc.css("dl.productView-info").map { |list| definition_pairs(list) }.reject(&:empty?)
          lists.max_by(&:size) || []
        end
      end

      # "Label: value" lines in the description. Older FNC listings keep their
      # specifications there instead of in specification fields.
      def description_fields
        @description_fields ||= description_lines.filter_map do |line|
          match = line.match(SPEC_LINE) or next
          [ match[1].strip, match[2].strip ]
        end
      end

      def json_ld_product
        @json_ld_product ||= doc.css("script[type='application/ld+json']").filter_map { |script| parse_json(script.text) }
                                .flat_map { |data| data.is_a?(Array) ? data : [ data ] }
                                .find { |data| data.is_a?(Hash) && Array(data["@type"]).include?("Product") }
      end

      # `var BCData = {...}` as rendered by the theme: base price, stock and option state.
      def bc_data
        @bc_data ||= begin
          script = doc.css("script").map(&:text).find { |text| text.include?("var BCData") }
          json = script && script[script.index("{")..script.rindex("}")]
          (json && parse_json(json))&.dig("product_attributes") || {}
        end
      end

      # The quantity the storefront states for the product as shown, before any
      # option is chosen. FNC states one for goods in stock and none for pre-orders.
      def stock_quantity
        Normalization::Quantity.parse(bc_data["stock"])
      end

      # The price the storefront shows before any option is chosen. For pre-orders
      # with a payment option this is the *deposit*, not the full price.
      def listed_price
        @listed_price ||= begin
          price = bc_data.dig("price", "without_tax") || bc_data.dig("price", "with_tax") || {}
          amount = Normalization::Currency.decimal(price["value"])
          if amount
            Normalization::Currency::Amount.new(amount: amount, currency: Normalization::Currency.code(price["currency"]) || currency, raw: price["formatted"].to_s)
          else
            text = json_ld_product&.dig("offers", "price") || meta("product:price:amount")
            Normalization::Currency.parse(text, default_currency: currency)
          end
        end
      end

      def currency
        @currency ||= [
          bc_data.dig("price", "without_tax", "currency"),
          json_ld_product&.dig("offers", "priceCurrency"),
          meta("product:price:currency"),
          doc.at_css("[data-currency-code]")&.[]("data-currency-code")
        ].filter_map { |value| Normalization::Currency.code(value) }.first
      end

      def options
        @options ||= doc.css("[data-product-option-change] [data-product-attribute], form[data-cart-item-add] [data-product-attribute]")
                        .uniq.filter_map { |node| build_option(node) }.uniq(&:id)
      end

      def payment_option = options.find(&:payment?)
      def variant_options = options.reject(&:payment?)

      def breadcrumbs
        @breadcrumbs ||= doc.css(".breadcrumbs .breadcrumb").map { |node| Normalization::Text.squish(node.text) }.reject(&:empty?)
      end

      # Category paths as assigned by the supplier, e.g. "Shop All/Pre-Order".
      def categories
        @categories ||= product_view&.[]("data-product-category").to_s.split(",").map { |c| Normalization::Text.squish(c) }.reject(&:empty?).uniq
      end

      def description_node
        @description_node ||= doc.at_css("#tab-description .description, #tab-description, .productView-details .product-description .description, .productView-description")
      end

      # Visible description text, one logical line per array element. Table rows
      # are flattened to "cell | cell" so no markup reaches API consumers.
      def description_lines
        @description_lines ||= begin
          node = description_node&.dup
          if node
            node.css("script, style, noscript").each(&:remove)
            node.css("tr").each { |row| row.replace("\n#{row.css('th, td').map { |cell| Normalization::Text.squish(cell.text) }.join(' | ')}\n") }
            node.css("br").each { |br| br.replace("\n") }
            node.css("p, div, li, h1, h2, h3, h4, h5, h6, table, ul, ol").each { |block| block.add_next_sibling("\n") }
            node.text.split(/\n+/).map { |line| Normalization::Text.squish(line) }
                .reject { |line| line.empty? || line.match?(/\Aread (more|less)\z/i) }
          else
            []
          end
        end
      end

      # The shipping costs the description states ("Estimated Shipping cost"),
      # row by row as the supplier wrote them, in page order:
      #   [{ "region" => "United States", "cost" => "$40/40-65USD" }, …]
      # The table is recognised by its heading row, not by where it stands,
      # and read from the one copy of the description the page is read from.
      # A row is kept only where its cost states a number ("$USD" states
      # none), and a scale or version only where one is stated ("/" states
      # none). Nothing is read as an amount or converted: what a person sees
      # beside the shipping cost they enter (owner, 2026-12-11), not a value.
      def shipping_costs
        @shipping_costs ||= description_node ? description_node.css("table").flat_map { |table| shipping_rows(table) } : []
      end

      private

      def shipping_rows(table)
        rows = table.xpath("./tr | ./thead/tr | ./tbody/tr | ./tfoot/tr").map do |row|
          row.xpath("./th | ./td").map { |cell| Normalization::Text.squish(cell.text) }
        end
        heading = rows.index { |cells| shipping_columns(cells) } or return []
        columns = shipping_columns(rows[heading])

        rows.drop(heading + 1).filter_map do |cells|
          cost = cells[columns["cost"]].to_s
          next unless cost.match?(/\d/)

          scale = columns["scale_version"] && cells[columns["scale_version"]].to_s
          { "region" => cells[columns["region"]].presence, "scale_version" => (scale unless scale.blank? || scale == "/"), "cost" => cost }.compact
        end
      end

      def shipping_columns(cells)
        columns = SHIPPING_COLUMNS.transform_values { |pattern| cells.index { |cell| cell.match?(pattern) } }
        columns if columns["region"] && columns["cost"]
      end

      def cart_form_product_id
        doc.at_css("form[data-cart-item-add] input[name='product_id']")&.[]("value")
      end

      def bootstrap_product_id
        doc.css("script").each do |script|
          match = script.text.match(/\\?"productId\\?"\s*:\s*(\d+)/)
          return match[1] if match
        end
        nil
      end

      def definition_pairs(list)
        list.css("dt").filter_map do |term|
          value_node = term.next_element
          next unless value_node&.name == "dd"
          next if value_node["data-product-sku"] || value_node["data-product-upc"] || term["class"].to_s.match?(/sku-label|upc-label/)

          label = Normalization::Text.squish(term.text).sub(/\s*[:：]\z/, "")
          value = Normalization::Text.squish(value_node.text)
          next if label.empty? || value.empty?

          [ label, value ]
        end
      end

      def build_option(node)
        radios = node.css("input[type='radio'][name^='attribute[']")
        select = node.at_css("select[name^='attribute[']")
        name = radios.first&.[]("name") || select&.[]("name")
        id = name.to_s[/attribute\[(\d+)\]/, 1] or return nil

        values =
          if radios.any?
            radios.map { |input| option_value(input["value"], radio_label(node, input)) }
          else
            select.css("option").reject { |option| option["value"].to_s.empty? }.map { |option| option_value(option["value"], option.text) }
          end
        values = values.reject { |value| value.id.to_s.empty? || value.label.empty? }
        return nil if values.empty?

        Option.new(id: id, label: option_label(node), type: node["data-product-attribute"].to_s, values: values)
      end

      def option_label(node)
        label = node.at_css("label.form-label--alternate") || node.css("label").find { |l| l["for"].blank? && l["data-product-attribute-value"].blank? }
        text = label ? label.xpath("text()").text : ""
        Normalization::Text.squish(text).sub(/\s*[:：]\z/, "")
      end

      def radio_label(node, input)
        label = node.at_css("label[for='#{input['id']}']") || node.at_css("label[data-product-attribute-value='#{input['value']}']")
        text = Normalization::Text.squish(label&.text)
        text = Normalization::Text.squish(label&.at_css("[title]")&.[]("title") || input["aria-label"]) if text.empty?
        text
      end

      def option_value(id, label)
        text = Normalization::Text.squish(label)
        OptionValue.new(id: id.to_s, label: text, payment_role: payment_role(text))
      end

      def payment_role(label)
        head = label.split(/[(（]/).first.to_s
        [ head, label ].each do |text|
          PAYMENT_ROLE_PATTERNS.each { |role, pattern| return role if text.match?(pattern) }
        end
        nil
      end

      def parse_json(text)
        JSON.parse(text, decimal_class: BigDecimal)
      rescue JSON::ParserError
        nil
      end
    end
  end
end
