module Stock
  module Storemate
    # The units of one purchase, as StoreMate's export writes them into one
    # text (docs/SHOPIFY.md, "StoreMate's export"):
    #
    #   #<unit> | warehouse: <name> | arrived: <day>[ | shipped: …][ | …]
    #   [ | sale: <name> | sale status: <state> | sale price: <amount>]
    #
    # joined by "; ". What is kept is a tally per warehouse and state, and
    # nothing else: not the unit's number, the sale's name, its price, a
    # carrier or a tracking number. The state of a sale is kept only as
    # whether it is closed.
    module Units
      SPLIT = /; (?=#\d+ \| warehouse: )/
      UNIT = /\A#\d+ \| warehouse: (?<warehouse>.+?) \| arrived: \d{4}-\d{2}-\d{2}(?<rest>(?: \| .*?)??)(?<sale> \| sale: .+ \| sale status: (?<status>[a-z_-]+) \| sale price: ?[0-9.]*)?\z/m
      # What names a sale behind the arrival, in whatever form. Where the
      # pattern above did not read it as one, the unit does not read: taken
      # for a unit without a sale, it would look free.
      NAMES_SALE = /(?:\A|[|;,])\s*sales?\b/i
      # StoreMate's Sale::CLOSED_STATUSES.
      CLOSED = %w[cancelled failed charged-back refunded trash].freeze

      module_function

      # [ { "warehouse", "linked", "closed", "count" } ], empty for a
      # purchase without units, or nil where one unit does not read.
      def read(text)
        states = text.to_s.strip.split(SPLIT).map do |unit|
          match = UNIT.match(unit) or return nil
          return nil if match[:sale].nil? && match[:rest].match?(NAMES_SALE)

          warehouse = match[:warehouse].squish
          return nil if warehouse.empty? || warehouse.length > StoremateWarehouse::NAME_LIMIT

          [ warehouse, match[:sale].present?, CLOSED.include?(match[:status]) ]
        end
        states.tally.map { |(warehouse, linked, closed), count| { "warehouse" => warehouse, "linked" => linked, "closed" => closed, "count" => count } }
      end
    end
  end
end
