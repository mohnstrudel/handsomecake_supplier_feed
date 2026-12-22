module Stock
  module Storemate
    # StoreMate's purchases export, one row per purchase (docs/SHOPIFY.md,
    # "StoreMate's export"). Of a row it keeps what #rows returns (the
    # attributes of a StorematePurchase) and nothing else; every other
    # column, the ones with customers' data among them, is not even read.
    #
    # A row that does not read is left out and listed by its line and a
    # code. Every cell is checked by a pattern before it is converted, and an
    # error passes on the name of its class alone: nothing of a cell reaches
    # a message.
    class Export
      COLUMNS = %w[
        purchase_id purchase_date order_reference amount product_id product_full_title variant_id variant variant_sku variant_deactivated_at
        shopify_product_id shopify_variant_id units_count units_linked_to_sales units
      ].freeze
      MAX_PURCHASES = 20_000

      # Why a row was left out, in words.
      REASONS = {
        "purchase" => "the purchase's number is not a whole number",
        "date" => "the purchase's date is not YYYY-MM-DD",
        "amount" => "the amount is not a whole number",
        "number" => "a product's or a variant's number is not a whole number: a spreadsheet program may have rewritten a long number",
        "units" => "the units cannot be read",
        "counts" => "the units do not agree with the export's own two counts",
        "error" => "the row could not be read"
      }.freeze

      # A row that is left out, with one of the codes of REASONS.
      Unreadable = Class.new(StandardError)
      private_constant :Unreadable

      # A number of StoreMate or the shop, below the limit of a bigint.
      ID = /\A\d{1,18}\z/
      COUNT = /\A\d{1,9}\z/
      DATE = /\A(\d{4})-(\d{2})-(\d{2})\z/

      # rows: the attributes of the purchases. unreadable: [ { "line", "reason" } ].
      attr_reader :rows, :unreadable

      def self.open(file) = new(Table.open(file, columns: COLUMNS))

      def initialize(table)
        @rows = []
        @unreadable = []
        @lines = {}
        read(table)
        raise Refused.new("empty", "The file names no purchase.") if rows.empty? && unreadable.empty?
      end

      private

      def read(table)
        count = 0
        table.each_row do |cells, line|
          raise Refused.new("too_many", "The file has more than #{MAX_PURCHASES.to_fs(:delimited)} purchases.") if (count += 1) > MAX_PURCHASES

          take(cells, line)
        end
      end

      def take(cells, line)
        rows << purchase(cells, line)
      rescue Refused
        raise
      rescue Unreadable => e
        unreadable << { "line" => line, "reason" => e.message }
      rescue StandardError => e
        unreadable << { "line" => line, "reason" => "error", "error" => e.class.name }
      end

      def purchase(cells, line)
        id = number(cells["purchase_id"], "purchase")
        once!(id, line)
        date = day(cells["purchase_date"])
        amount = count(cells["amount"], "amount")
        product = number(cells["product_id"])
        variant = cells["variant_id"] && number(cells["variant_id"])
        shop_product = cells["shopify_product_id"] && number(cells["shopify_product_id"])
        shop_variant = cells["shopify_variant_id"] && number(cells["shopify_variant_id"])
        units = Units.read(cells["units"]) or raise Unreadable, "units"
        total = units.sum { |entry| entry["count"] }
        linked = units.sum { |entry| entry["linked"] ? entry["count"] : 0 }
        raise Unreadable, "counts" unless [ total, linked ] == [ count(cells["units_count"], "counts"), count(cells["units_linked_to_sales"], "counts") ]

        {
          line: line, storemate_purchase_id: id, storemate_product_id: product, storemate_variant_id: variant,
          shopify_product_id: ("gid://shopify/Product/#{shop_product}" if shop_product), shopify_variant_id: ("gid://shopify/ProductVariant/#{shop_variant}" if shop_variant),
          sku: text(cells["variant_sku"], 255), title: text(cells["product_full_title"], 200), variant_title: text(cells["variant"], 100),
          deactivated: cells["variant_deactivated_at"].present?, purchased_on: date, order_reference: text(cells["order_reference"], 100),
          amount: amount, units_count: total, units: units
        }
      end

      # The purchase's number is what identifies it: a file that names one
      # twice is refused, also where the other row did not read.
      def once!(id, line)
        raise Refused.new("twice", "The file names a purchase twice (lines #{@lines[id]} and #{line}).") if @lines.key?(id)

        @lines[id] = line
      end

      def number(cell, code = "number")
        raise Unreadable, code unless cell.to_s.match?(ID)

        cell.to_i
      end

      def count(cell, code)
        raise Unreadable, code unless cell.to_s.match?(COUNT)

        cell.to_i
      end

      def day(cell)
        parts = DATE.match(cell.to_s)&.captures&.map(&:to_i)
        raise Unreadable, "date" unless parts && Date.valid_date?(*parts)

        Date.new(*parts)
      end

      def text(cell, limit) = cell&.squish&.truncate(limit).presence
    end
  end
end
