module Suppliers
  module Fnc
    # Builds product variants and decides their prices.
    #
    # FNC pre-orders show the *deposit* as the storefront price. The full price
    # is only charged when the shopper picks the "Full payment" value of the
    # "Payment Choice" option. Therefore:
    #
    # * the payment option never defines variants; all other choice options
    #   (figure scale, version, ...) do;
    # * the full price of a variant comes, in order of trust, from
    #   1. the storefront's own price for [variant options + "Full payment"]
    #      (`auxiliary["option_prices"]`, fetched by the adapter),
    #   2. the "Price" specification field,
    #   3. the "Price:" line of the description's payment plan;
    # * the listed price is used as the full price only when the product has no
    #   payment option and nothing on the page declares a deposit;
    # * disagreement between sources is reported as a warning, and a price that
    #   cannot be established stays nil. Deposits and instalments are kept in
    #   their own fields and never promoted to the full price.
    class VariantParser
      Result = Data.define(:variants, :warnings)
      Lookup = Data.define(:price, :currency, :variant_id, :instock, :stock, :image_template)

      DEFAULT_MAX_VARIANTS = 24
      PRICE_LABELS = [ "price", "full price", "total price", "retail price" ].freeze
      DEPOSIT_LABELS = [ "deposit", "deposit price", "down payment" ].freeze
      INSTALLMENT_LINE = /\A((?:first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth|\d+(?:st|nd|rd|th)) month)\s*[:：]\s*(.+)\z/i
      SIZE_LABEL = /\A(?:product\s+)?(?:size|dimensions?)\s+(.+)\z/i

      def initialize(page, auxiliary: {}, max_variants: DEFAULT_MAX_VARIANTS)
        @page = page
        @auxiliary = auxiliary || {}
        @max_variants = max_variants
        @warnings = []
      end

      def call
        @result ||= begin
          variants = combinations.each_with_index.map { |combination, index| build_variant(combination, index) }
          drop_shared_external_ids(variants)
          Result.new(variants: variants, warnings: @warnings.uniq)
        end
      end

      # Storefront price lookups needed for exact per-variant prices:
      # [{ "variant_key" =>, "role" => "full"|"deposit"|"single", "selection" => { attribute_id => value_id } }]
      def price_queries
        payment = @page.payment_option
        return [] if payment.nil? && @page.variant_options.empty?

        combinations.flat_map do |combination|
          selection = combination.to_h { |option, value| [ option.id, value.id ] }
          key = variant_key(combination)
          if payment
            %i[full deposit].filter_map do |role|
              value = payment.values.find { |candidate| candidate.payment_role == role } or next
              { "variant_key" => key, "role" => role.to_s, "selection" => selection.merge(payment.id => value.id) }
            end
          else
            [ { "variant_key" => key, "role" => "single", "selection" => selection } ]
          end
        end
      end

      def variant_key(combination)
        return "default" if combination.empty?

        combination.sort_by { |option, _| option.id.to_i }.map { |option, value| "#{option.id}:#{value.id}" }.join("|")
      end

      # Array of option/value combinations; [[]] for a product without variant options.
      def combinations
        @combinations ||= begin
          options = @page.variant_options
          all = options.empty? ? [ [] ] : options.map { |option| option.values.map { |value| [ option, value ] } }.then { |first, *rest| first.product(*rest) }
          if all.size > @max_variants
            warn("too_many_variants", "The product has #{all.size} option combinations; only the first #{@max_variants} are tracked.", field: "variants")
            all = all.first(@max_variants)
          end
          all
        end
      end

      private

      # When an option is a BigCommerce "modifier" rather than a true variant
      # option, every combination reports the same base variant ID. An ID shared
      # by several of our variants identifies none of them, so it is kept only
      # in the raw data.
      def drop_shared_external_ids(variants)
        shared = variants.filter_map(&:external_id).tally.select { |_, count| count > 1 }.keys
        variants.each do |variant|
          next unless shared.include?(variant.external_id)

          variant.raw["base_variant_id"] = variant.external_id
          variant.external_id = nil
        end
      end

      def build_variant(combination, index)
        key = variant_key(combination)
        prices = resolve_prices(combination, key)
        lookups = lookups_for(key)
        lookup = lookups.values.compact.first

        VariantData.new(
          key: key,
          external_id: lookups.values.filter_map { |l| l&.variant_id }.first&.to_s,
          name: combination.empty? ? "Default" : combination.map { |_, value| value.label }.join(" / "),
          options: combination.to_h { |option, value| [ option.label.presence || option.id, value.label ] },
          scale: variant_scale(combination),
          full_price: prices[:full],
          deposit_price: prices[:deposit],
          remaining_balance: prices[:full] && prices[:deposit] ? prices[:full] - prices[:deposit] : nil,
          installment_plan: installment_plan(combination),
          currency: @page.currency || lookup&.currency,
          price_source: prices[:source],
          dimensions: variant_dimensions(combination),
          availability: variant_availability(combination, lookups),
          stock_quantity: variant_stock(combination, lookups),
          position: index,
          raw: {
            "option_value_ids" => combination.to_h { |option, value| [ option.id, value.id ] },
            "price_candidates" => prices[:candidates],
            "image_template" => lookups.values.filter_map { |l| l&.image_template }.first
          }.compact
        )
      end

      # --- prices ------------------------------------------------------------

      def resolve_prices(combination, key)
        lookups = lookups_for(key)
        label = combination.empty? ? "the product" : "variant #{combination.map { |_, v| v.label }.join(' / ')}"

        # When the storefront already answered, list-mapping problems in the
        # secondary sources are not worth a warning.
        full_candidates = {
          "storefront_option_price" => lookups[:full]&.price,
          "specification_field" => mapped(field_amounts(PRICE_LABELS), combination, "Price", quiet: lookups[:full].present?),
          "description_payment_plan" => mapped(description_amounts(/\Aprice\z/i), combination, "Price", quiet: true)
        }
        deposit_candidates = {
          "storefront_option_price" => lookups[:deposit]&.price,
          "specification_field" => mapped(field_amounts(DEPOSIT_LABELS), combination, "Deposit", quiet: lookups[:deposit].present?),
          "description_payment_plan" => mapped(description_amounts(/\Adeposit\z/i), combination, "Deposit", quiet: true)
        }

        charged = lookups[:single]&.price || (combination.empty? || @page.variant_options.empty? ? @page.listed_price&.amount : nil)
        if @page.payment_option.nil? && charged
          declared_deposit = deposit_candidates.values.compact.first
          if declared_deposit && declared_deposit == charged
            deposit_candidates = { "listed_price" => charged }.merge(deposit_candidates)
          elsif declared_deposit.nil?
            full_candidates = full_candidates.merge("listed_price" => charged)
          else
            warn("price_role_unclear", "The listed price #{money(charged)} for #{label} matches neither the declared deposit nor a payment option.", field: "full_price")
          end
        elsif @page.payment_option && deposit_candidates.values.compact.empty? && @page.variant_options.empty? && @page.listed_price
          # A payment option exists, so the listed price is what "Deposit Only" charges.
          deposit_candidates = deposit_candidates.merge("listed_price" => @page.listed_price.amount)
        end

        full, full_source = pick(full_candidates, "full price", label, "full_price_mismatch")
        deposit, = pick(deposit_candidates, "deposit", label, "deposit_mismatch")

        if full && deposit && deposit > full
          warn("price_inconsistent", "For #{label} the deposit #{money(deposit)} exceeds the full price #{money(full)}; both were discarded.", field: "full_price", severity: "error")
          full = deposit = full_source = nil
        end
        if full.nil?
          warn("full_price_unknown", "The full purchase price of #{label} could not be determined reliably.", field: "full_price", severity: "error")
        end

        {
          full: full, deposit: deposit, source: full_source,
          candidates: {
            "full" => full_candidates.compact.transform_values { |amount| money(amount) },
            "deposit" => deposit_candidates.compact.transform_values { |amount| money(amount) }
          }.reject { |_, v| v.empty? }.presence
        }
      end

      def pick(candidates, noun, label, mismatch_code)
        present = candidates.compact
        return [ nil, nil ] if present.empty?

        source, amount = present.first
        if present.values.uniq.size > 1
          listing = present.map { |name, value| "#{name.tr('_', ' ')} #{money(value)}" }.join(", ")
          warn(mismatch_code, "Sources disagree on the #{noun} of #{label}: #{listing}. Using #{source.tr('_', ' ')}.", field: noun.tr(" ", "_"))
        end
        [ amount, source ]
      end

      def lookups_for(key)
        @lookups ||= Array(@auxiliary["option_prices"]).each_with_object({}) do |entry, index|
          next unless entry.is_a?(Hash) && entry["status"].to_i == 200 && entry["body"].present?

          lookup = parse_lookup(entry["body"]) or next
          (index[entry["variant_key"]] ||= {})[entry["role"].to_s.to_sym] = lookup
        end
        @lookups.fetch(key, {})
      end

      def parse_lookup(body)
        data = JSON.parse(body, decimal_class: BigDecimal)["data"]
        return nil unless data.is_a?(Hash)

        price = data.dig("price", "without_tax") || data.dig("price", "with_tax") || {}
        amount = Normalization::Currency.decimal(price["value"])
        return nil if amount.nil?

        Lookup.new(
          price: amount, currency: Normalization::Currency.code(price["currency"]), variant_id: data["v3_variant_id"],
          instock: data["instock"], stock: Normalization::Quantity.parse(data["stock"]),
          image_template: data["image"].is_a?(Hash) ? data.dig("image", "data") : nil
        )
      rescue JSON::ParserError, TypeError
        nil
      end

      def field_amounts(labels)
        value = field_value(labels)
        value ? Normalization::Currency.parse_list(value, default_currency: @page.currency).map(&:amount) : []
      end

      def description_amounts(label_pattern)
        @page.description_fields.each do |label, value|
          next unless label.match?(label_pattern)

          amounts = Normalization::Currency.parse_list(value.sub(/[(（].*\z/, ""), default_currency: @page.currency).map(&:amount)
          return amounts if amounts.any?
        end
        []
      end

      def field_value(labels)
        @page.custom_fields.find { |label, _| labels.include?(label.downcase) }&.last
      end

      # Maps a slash-separated value list ("239USD/349USD") onto a variant.
      # One value applies to every variant. Several values are matched by
      # position to the single variant option that has the same number of
      # values; anything else is ambiguous and yields nil.
      def mapped(list, combination, field, quiet: false)
        return nil if list.empty?
        return list.first if list.size == 1

        candidates = @page.variant_options.select { |option| option.values.size == list.size }
        if candidates.size != 1
          unless quiet
            warn("price_list_mapping_ambiguous", "#{field} lists #{list.size} values that cannot be matched to the product options unambiguously.", field: field.downcase)
          end
          return nil
        end

        option = candidates.first
        value = combination.find { |candidate, _| candidate.id == option.id }&.last
        index = option.values.index(value)
        if option.scale? && field_scales.size == list.size
          index = field_scales.index(Normalization::Scale.parse(value.label)) || index
        end
        index ? list[index] : nil
      end

      def field_scales
        @field_scales ||= Normalization::Scale.parse_all(field_value([ "scale" ]))
      end

      def installment_plan(combination)
        @page.description_lines.filter_map do |line|
          match = line.match(INSTALLMENT_LINE) or next
          amounts = Normalization::Currency.parse_list(match[2], default_currency: @page.currency).map(&:amount)
          amount = mapped(amounts, combination, "Payment plan", quiet: true) or next
          { "label" => match[1].capitalize, "amount" => Normalization::Currency.format(amount) }
        end
      end

      # --- attributes ----------------------------------------------------------

      def variant_scale(combination)
        from_option = combination.filter_map { |option, value| option.scale? ? Normalization::Scale.parse(value.label) : nil }.first
        from_option || (field_scales.size == 1 ? field_scales.first : nil)
      end

      # "Size 1:6" / "Size 1:4" style fields belong to the variant whose option value they name.
      def variant_dimensions(combination)
        return nil if combination.empty?

        @page.custom_fields.each do |label, value|
          qualifier = label[SIZE_LABEL, 1] or next
          matches = combination.any? do |_, option_value|
            scale = Normalization::Scale.parse(option_value.label)
            (scale && scale == Normalization::Scale.parse(qualifier)) || option_value.label.casecmp?(qualifier.strip)
          end
          return Normalization::Dimensions.parse(value) if matches
        end
        nil
      end

      def variant_availability(combination, lookups)
        return "out_of_stock" if lookups.values.compact.any? { |lookup| lookup.instock == false }

        in_stock_ids = Array(@page.bc_data["in_stock_attributes"]).map(&:to_s)
        return nil if in_stock_ids.empty? || combination.empty?

        combination.all? { |_, value| in_stock_ids.include?(value.id) } ? nil : "out_of_stock"
      end

      # The quantity the storefront states for this variant: the figure of its
      # own price lookup, or the product's figure when there are no options.
      # nil when none is stated. "Sold out" without a number is an availability,
      # not a quantity, and is not turned into zero here.
      def variant_stock(combination, lookups)
        stated = lookups.values.compact.filter_map(&:stock)
        return stated.min if stated.any?

        combination.empty? ? @page.stock_quantity : nil
      end

      def money(amount)
        "#{Normalization::Currency.format(amount)} #{@page.currency}".strip
      end

      def warn(code, message, field: nil, severity: "review")
        @warnings << Warning.build(code, message, field: field, severity: severity)
      end
    end
  end
end
