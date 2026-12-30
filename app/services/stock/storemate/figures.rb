module Stock
  module Storemate
    # The numbers of one upload or reading as a whole: its units, the free
    # ones and its warehouses, by one query that adds the units up in the
    # database. For the page "Purchases" and for the comparison of two readings:
    # neither needs the purchases themselves, and all of them are much for a
    # small dyno (#21). Which unit is free is Holdings' rule, and
    # figures_spec.rb holds the two together.
    class Figures
      # Two readings further apart than this: a person looks first (#21).
      FAR = Rational(20, 100)

      attr_reader :upload

      def initialize(upload)
        @upload = upload
      end

      def units = groups.sum(&:count)
      # Without a sale, in a warehouse that counts.
      def free = groups.sum { |group| group.free? ? group.count : 0 }
      # Without a sale, in a warehouse nobody decided about.
      def undecided = groups.sum { |group| !group.linked && group.counts.nil? ? group.count : 0 }
      # The free units less those sold and not linked yet, variant by variant:
      # what is sold of one is never taken from another.
      def left
        @left ||= groups.select(&:free?).group_by { |group| [ group.product, group.variant ] }.sum do |(product, variant), found|
          [ found.sum(&:count) - (variant ? upload.unlinked_sales.dig(product.to_s, variant.to_s).to_i : 0), 0 ].max
        end
      end

      def warehouses
        @warehouses ||= groups.group_by(&:key).values.map do |found|
          first = found.first
          Holdings::Warehouse.new(number: first.number, name: first.name, units: found.sum(&:count), without_sale: found.sum { |group| group.linked ? 0 : group.count }, counts: first.counts,
                                  before: (decisions.name(first.number) if upload.api?))
        end.sort_by { |warehouse| [ -warehouse.units, warehouse.name ] }
      end

      def undecided_warehouses = warehouses.reject(&:decided?)
      def decided? = undecided_warehouses.empty?
      # How many of StoreMate's variants have a unit without a sale in a warehouse nobody decided about.
      def variants_held_up = groups.select { |group| !group.linked && group.counts.nil? }.map { |group| [ group.product, group.variant ] }.uniq.size

      # Whether a person looks before this reading takes the place of the other (#21).
      def far_from?(other) = far?(other.units, units) || far?(other.left, left)

      private

      Group = Data.define(:product, :variant, :number, :name, :linked, :count, :counts) do
        def key = number || name
        def free? = !linked && counts == true
      end
      private_constant :Group

      def far?(before, now) = before.zero? ? now.positive? : (now - before).abs > before * FAR
      def decisions = @decisions ||= WarehouseDecisions.new(upload)

      def groups
        @groups ||= StorematePurchase.where(upload: upload).joins("CROSS JOIN LATERAL jsonb_array_elements(units) AS entry")
                                     .group(:storemate_product_id, :storemate_variant_id, Arel.sql("(entry->>'warehouse_id')::bigint"), Arel.sql("entry->>'warehouse'"), Arel.sql("(entry->>'linked')::boolean"))
                                     .pluck(:storemate_product_id, :storemate_variant_id, Arel.sql("(entry->>'warehouse_id')::bigint"), Arel.sql("entry->>'warehouse'"), Arel.sql("(entry->>'linked')::boolean"),
                                            Arel.sql("SUM((entry->>'count')::bigint)::bigint"))
                                     .map { |product, variant, number, name, linked, count| Group.new(product: product, variant: variant, number: number, name: name, linked: linked, count: count, counts: decisions.counts(number, name)) }
      end
    end
  end
end
