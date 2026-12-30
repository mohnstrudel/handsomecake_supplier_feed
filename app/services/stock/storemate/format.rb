module Stock
  module Storemate
    # What StoreMate's API is asked and what it answers with (#21;
    # docs/SHOPIFY.md, "StoreMate over its API"): the path and every field by
    # its name and kind. Nothing else in the application names one of them, so
    # that a change of the endpoint is a change of this file.
    #
    # A field that is not here is never looked at: it is not kept, not logged
    # and in no message. A message names a field by the name written here and
    # an entry by its position, never by a value.
    module Format
      PATH = "/api/v1/purchased_units".freeze
      META = "meta".freeze

      # name: StoreMate's. kind: a method of Kinds. optional: may be left out.
      Field = Data.define(:name, :kind, :optional) do
        def initialize(name:, kind:, optional: false) = super
      end
      # name: the list's. count: the field of META with the number of its entries.
      List = Data.define(:name, :count, :fields)

      def self.fields(**table) = table.transform_values { |(name, kind, *options)| Field.new(name: name, kind: kind, optional: options.include?(:optional)) }.freeze

      # What names a product and a variant, in every list that has them.
      TITLES = { title: [ "product_title", :text ], variant_title: [ "variant_title", :text ] }.freeze
      VARIANT = { product: [ "product_id", :id ], variant: [ "variant_id", :id_or_none ] }.freeze
      IN_SHOP = { shop_product: [ "shopify_product_id", :shop_product ], shop_variant: [ "shopify_variant_id", :shop_variant ], sku: [ "sku", :text ] }.freeze

      # A last load of the shop's sales that is missing is none (#21, "What a bad answer does").
      TIMES = fields(generated_at: [ "generated_at", :time ], sales_known_until: [ "shopify_sales_synced_at", :time_or_none, :optional ], failed_sales: [ "failed_sales_count", :count ])

      UNITS = List.new(name: "units", count: "units_count", fields: fields(
        id: [ "id", :id ], purchase: [ "purchase_id", :id ], date: [ "purchase_date", :day ], paid: [ "purchase_paid", :flag ], **VARIANT, **TITLES, **IN_SHOP,
        deactivated: [ "variant_deactivated", :flag ], warehouse_id: [ "warehouse_id", :id ], warehouse: [ "warehouse_name", :warehouse ],
        linked: [ "sale_linked", :flag ], sale_status: [ "sale_status", :text ]
      ))
      UNLINKED_SALES = List.new(name: "unlinked_sales", count: "unlinked_sales_count", fields: fields(
        **VARIANT, **TITLES, shop_variant: [ "shopify_variant_id", :shop_variant ], quantity: [ "quantity", :quantity ]
      ))
      # StoreMate may leave out whether the variant is deactivated here (as its first version does).
      WITHOUT_UNITS = List.new(name: "purchases_without_units", count: "purchases_without_units_count", fields: fields(
        purchase: [ "purchase_id", :id ], date: [ "purchase_date", :day ], **VARIANT, **TITLES, **IN_SHOP, deactivated: [ "variant_deactivated", :flag_or_none, :optional ], quantity: [ "quantity", :quantity ]
      ))
      LISTS = [ UNITS, UNLINKED_SALES, WITHOUT_UNITS ].freeze

      # Reads a value of one kind: the value to keep, or WRONG.
      module Kinds
        WRONG = Object.new.freeze
        IDS = (1...10**18)
        COUNTS = (0...10**9)

        module_function

        def id(value) = value.is_a?(Integer) && IDS.cover?(value) ? value : WRONG
        def id_or_none(value) = value.nil? ? nil : id(value)
        def count(value) = value.is_a?(Integer) && COUNTS.cover?(value) ? value : WRONG
        def quantity(value) = value == 0 ? WRONG : count(value)
        def flag(value) = [ true, false ].include?(value) ? value : WRONG
        def flag_or_none(value) = value.nil? ? nil : flag(value)
        # The text squished, nil for none. PostgreSQL takes no NUL.
        def text(value)
          return nil if value.nil?

          value.is_a?(String) && value.valid_encoding? && value.exclude?("\0") ? value.squish.presence : WRONG
        end

        # A decision about a warehouse is by its whole name: none is cut.
        def warehouse(value)
          name = text(value)
          name.is_a?(String) && name.length <= StoremateWarehouse::NAME_LIMIT ? name : WRONG
        end

        def shop_product(value) = gid(value, "Product")
        def shop_variant(value) = gid(value, "ProductVariant")
        def gid(value, type) = value.nil? || (value.is_a?(String) && value.match?(%r{\Agid://shopify/#{type}/\d{1,18}\z})) ? value : WRONG

        def day(value)
          parts = Export::DATE.match(value)&.captures&.map(&:to_i) if value.is_a?(String)
          parts && Date.valid_date?(*parts) ? Date.new(*parts) : WRONG
        end

        # Time.iso8601 makes the first of the next month of a day that is none.
        def time(value)
          value.is_a?(String) && value.match?(UnlinkedSales::TIME) && !day(value[0, 10]).equal?(WRONG) ? Time.iso8601(value) : WRONG
        rescue ArgumentError
          WRONG
        end

        def time_or_none(value) = value.nil? ? nil : time(value)
      end

      module_function

      # The fields of one entry by this application's names. where: says in a
      # message which entry it is.
      def read(fields, entry, where)
        raise Refused.new("kind", "StoreMate's answer: #{where} is not an object.") unless entry.is_a?(Hash)

        fields.transform_values do |field|
          value = entry.key?(field.name) || field.optional ? Kinds.public_send(field.kind, entry[field.name]) : Kinds::WRONG
          raise Refused.new("field", "StoreMate's answer: #{where}, #{field.name} is missing or of the wrong kind.") if value.equal?(Kinds::WRONG)

          value
        end
      end
    end
  end
end
