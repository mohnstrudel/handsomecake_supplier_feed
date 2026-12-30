module Stock
  module Storemate
    # One answer of StoreMate's API, checked as a whole (#21; docs/SHOPIFY.md,
    # "StoreMate over its API"), as what Export and UnlinkedSales give of the
    # two files, so that everything behind them reads it unchanged.
    #
    # One wrong value refuses all of it: an entry that is left out may be a
    # sale, and its unit would look free. Refused says which field of which
    # entry, never a value.
    class Answer
      # Part of the digest: raised where a release keeps more or something
      # else of the same answer, so that the reading is written again.
      VERSION = 1
      # The limits of the texts, as for the export.
      SKU, TITLE, VARIANT_TITLE = 255, 200, 100
      # What every unit of a purchase says the same of.
      OF_PURCHASE = %i[date paid product variant shop_product shop_variant sku title variant_title deactivated].freeze
      private_constant :SKU, :TITLE, :VARIANT_TITLE, :OF_PURCHASE

      # rows: the attributes of the purchases (StorematePurchase), by their
      # number. unlinked_sales: as UnlinkedSales#units. unlinked_sales_titles:
      # [ { "product", "variant", "title", "variant_title", "shopify_variant_id" } ].
      # sales_known_until: nil where StoreMate states none.
      attr_reader :rows, :unlinked_sales, :unlinked_sales_titles, :generated_at, :sales_known_until, :failed_sales_count

      def initialize(body)
        raise Refused.new("kind", "StoreMate's answer is not an object.") unless body.is_a?(Hash)

        times(body)
        lists = Format::LISTS.to_h { |list| [ list, entries(body, list) ] }
        @purchases = {}
        @warehouses = {}
        units(lists[Format::UNITS])
        without_units(lists[Format::WITHOUT_UNITS])
        sales(lists[Format::UNLINKED_SALES])
        too_many! if @purchases.size > Export::MAX_PURCHASES
        @rows = @purchases.sort.each_with_index.map { |(id, purchase), index| row(id, purchase, index + 1) }
        @purchases = @warehouses = nil
      end

      def units_count = @units_count ||= rows.sum { |row| row[:units_count] }
      # The counts kept for good, for a look back over the readings.
      def summary
        {
          "units" => units_count, "without_sale" => rows.sum { |row| row[:units].sum { |entry| entry["linked"] ? 0 : entry["count"] } },
          "unlinked_sales" => unlinked_sales.values.sum { |variants| variants.values.sum }, "missing_units" => rows.sum { |row| row[:amount] - row[:units_count] }
        }
      end

      # Of what the answer says, in an order of its own; not of its times.
      def digest
        @digest ||= Digest::SHA256.new.tap do |digest|
          digest << JSON.generate([ VERSION, unlinked_sales, unlinked_sales_titles ])
          rows.each { |row| digest << JSON.generate(row) }
        end.hexdigest
      end

      private

      def times(body)
        @meta = body[Format::META]
        values = Format.read(Format::TIMES, @meta, Format::META)
        @generated_at, @sales_known_until, @failed_sales_count = values.values_at(:generated_at, :sales_known_until, :failed_sales)
        return if sales_known_until.nil? || sales_known_until <= generated_at

        raise Refused.new("times", "StoreMate's answer: the sales are said to be known until after the answer was made.")
      end

      # A list that is there and has as many entries as the answer says.
      def entries(body, list)
        found = body[list.name]
        raise Refused.new("field", "StoreMate's answer: #{list.name} is missing or not a list.") unless found.is_a?(Array)

        stated = Format.read(Format.fields(count: [ list.count, :count ]), @meta, Format::META).fetch(:count)
        raise Refused.new("counts", "StoreMate's answer: #{list.name} has #{found.size} entries, and #{list.count} says #{stated}.") unless found.size == stated

        found
      end

      def each(list, entries)
        entries.each.with_index(1) do |entry, position|
          where = "#{list.name}, entry #{position}"
          yield Format.read(list.fields, entry, where), where
        end
      end

      def units(entries)
        seen = Set.new
        each(Format::UNITS, entries) do |unit, where|
          raise Refused.new("twice", "StoreMate's answer: #{where} is a unit that was named before.") unless seen.add?(unit[:id])
          raise Refused.new("sale", "StoreMate's answer: #{where} has a sale's status and no sale.") if unit[:sale_status] && !unit[:linked]

          same!(@warehouses[unit[:warehouse_id]] ||= unit[:warehouse], unit[:warehouse], where, "warehouse")
          said = unit.slice(*OF_PURCHASE)
          purchase = @purchases[unit[:purchase]] ||= { said: said, units: Hash.new(0), missing: 0 }
          same!(purchase[:said], said, where, "purchase")
          purchase[:units][[ unit[:warehouse], unit[:warehouse_id], unit[:linked], Units::CLOSED.include?(unit[:sale_status]) ]] += 1
        end
      end

      # A purchase that lacks units: all of them, or some. Whether it is paid is
      # said of a unit alone.
      def without_units(entries)
        seen = Set.new
        each(Format::WITHOUT_UNITS, entries) do |lacking, where|
          raise Refused.new("twice", "StoreMate's answer: #{where} is a purchase that was named before.") unless seen.add?(lacking[:purchase])

          said = lacking.except(:purchase, :quantity)
          # Where StoreMate does not say it, what the units of the purchase say holds. Without a
          # unit the variant is taken for an active one: its number is in doubt then
          # (units_missing), and never too high.
          said.delete(:deactivated) if said[:deactivated].nil?
          purchase = @purchases[lacking[:purchase]] ||= { said: said, units: {}, missing: 0 }
          same!(purchase[:said].slice(*said.keys), said, where, "purchase")
          purchase[:missing] = lacking[:quantity]
        end
      end

      def sales(entries)
        @unlinked_sales = {}
        @unlinked_sales_titles = []
        each(Format::UNLINKED_SALES, entries) do |sale, where|
          of_product = (unlinked_sales[sale[:product].to_s] ||= {})
          key = sale[:variant]&.to_s || UnlinkedSales::NO_VARIANT
          raise Refused.new("twice", "StoreMate's answer: #{where} is a product and variant that were named before.") if of_product.key?(key)

          of_product[key] = sale[:quantity]
          unlinked_sales_titles << { "product" => sale[:product], "variant" => sale[:variant], "title" => cut(sale[:title], TITLE), "variant_title" => cut(sale[:variant_title], VARIANT_TITLE),
                                     "shopify_variant_id" => sale[:shop_variant] }
        end
        @unlinked_sales = unlinked_sales.sort.to_h { |product, variants| [ product, variants.sort.to_h ] }
        unlinked_sales_titles.sort_by! { |entry| [ entry["product"], entry["variant"].to_i ] }
      end

      # As for the export: more would not fit the memory of the smallest dyno.
      def too_many! = raise(Refused.new("too_many", "StoreMate's answer has more than #{Export::MAX_PURCHASES.to_fs(:delimited)} purchases."))

      def same!(before, now, where, what)
        raise Refused.new("apart", "StoreMate's answer: #{where} says something else of its #{what} than an entry before it.") unless before == now
      end

      def row(id, purchase, line)
        said = purchase[:said]
        count = purchase[:units].values.sum
        {
          line: line, storemate_purchase_id: id, storemate_product_id: said[:product], storemate_variant_id: said[:variant], shopify_product_id: said[:shop_product],
          shopify_variant_id: said[:shop_variant], sku: cut(said[:sku], SKU), title: cut(said[:title], TITLE), variant_title: cut(said[:variant_title], VARIANT_TITLE),
          deactivated: said[:deactivated] || false, purchased_on: said[:date], paid: said[:paid], amount: count + purchase[:missing], units_count: count,
          units: purchase[:units].sort_by { |(_, warehouse_id, linked, closed), _| [ warehouse_id, linked ? 1 : 0, closed ? 1 : 0 ] }.map do |(warehouse, warehouse_id, linked, closed), units|
            { "warehouse" => warehouse, "warehouse_id" => warehouse_id, "linked" => linked, "closed" => closed, "count" => units }
          end
        }
      end

      def cut(text, limit) = text&.truncate(limit)
    end
  end
end
