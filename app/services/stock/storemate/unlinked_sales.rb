module Stock
  module Storemate
    # The second, optional file: how many units of a product and a variant
    # StoreMate has sold and not linked to a bought unit yet (the console
    # script of docs/SHOPIFY.md, "StoreMate's export", writes it). It names
    # no customer, no order and no price.
    #
    # A wrong value refuses the file: a sale that is left out would make a
    # unit look free. A file with its header alone says that no such sale is
    # open; the time it was made is then not known.
    class UnlinkedSales
      COLUMNS = %w[product_id variant_id sold_not_linked exported_at].freeze
      # The key of the sales that name no variant.
      NO_VARIANT = "0".freeze
      NAME = "sales file".freeze
      TIME = /\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,9})?(?:Z|[+-]\d{2}:\d{2})\z/

      # units: { "<product>" => { "<variant>" or NO_VARIANT => units } }
      attr_reader :units, :exported_at

      def self.open(file) = new(Table.open(file, columns: COLUMNS, name: NAME))

      def initialize(table)
        @units = {}
        table.each_row { |cells, line| take(cells) || refuse(line) }
      end

      private

      def take(cells)
        product, variant, sold = cells.values_at("product_id", "variant_id", "sold_not_linked")
        return false unless product.to_s.match?(Export::ID) && (variant.nil? || variant.match?(Export::ID)) && sold.to_s.match?(Export::COUNT) && sold.to_i.positive?

        at = time(cells["exported_at"])
        return false if at.nil? || (exported_at && exported_at != at)

        @exported_at = at
        of_product = (units[product.to_i.to_s] ||= {})
        key = variant ? variant.to_i.to_s : NO_VARIANT
        return false if of_product.key?(key)

        of_product[key] = sold.to_i
        true
      end

      def time(cell)
        Time.iso8601(cell) if cell.to_s.match?(TIME)
      rescue ArgumentError
        nil
      end

      def refuse(line) = raise(Refused.new("sales_value", "The sales file has a value that cannot be read: line #{line}."))
    end
  end
end
