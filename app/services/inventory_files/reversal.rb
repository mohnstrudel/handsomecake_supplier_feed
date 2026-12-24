module InventoryFiles
  # What the file that undoes another one would say now (#51; docs/SHOPIFY.md,
  # "The stock file"): for each of its rows the number that was there
  # before, with the number of that file as "On hand (current)", so that
  # Shopify refuses a row whose number changed since. From the database
  # alone, and it writes nothing.
  #
  # It rests on a reading of the shop that was started after the file was
  # made, and takes a row only where that reading found the file's number: a
  # row Shopify never took has nothing to put back. A variant the import
  # keeps by now, or a product it knows, is not put back: its stock is the
  # import's.
  class Reversal
    Beside = Data.define(:row, :reason)

    attr_reader :list, :file

    def initialize(list:, file:, now: Time.current)
      @list = list
      @file = file
      @now = now
    end

    def reading = @list.reading
    def header = defined?(@header) ? @header : @header = InventoryHeader.current

    def blockers
      @blockers ||= [
        (:not_reversible unless @file.reversible?),
        (:no_reading unless reading),
        (:reading_old if reading&.old?(@now)),
        (:reading_partly if reading && @list.variants.size != reading.variants_count),
        (:reading_before if reading && !Check.after?(reading, @file)),
        (:other_location if reading && !Check.same_place?(reading, @file)),
        (:no_header unless header)
      ].compact.freeze
    end

    def rows = worked_out.fetch(:rows)
    # { why a row is not put back => how many }: kept, gone, not_stocked, not_there (the shop has another number than the file said), cells.
    def left_out = worked_out.fetch(:beside).map(&:reason).tally

    private

    def worked_out
      @worked_out ||= begin
        found = { rows: [], beside: [] }
        if reading
          variants = @list.variants.index_by(&:variant_id)
          @file.rows.each do |row|
            variant = variants[row.shopify_variant_id]
            reason = reason_beside(variant, row)
            reason ? found[:beside] << Beside.new(row: row, reason: reason) : found[:rows] << back(variant, row)
          end
        end
        found
      end
    end

    def reason_beside(variant, row)
      return :gone unless variant
      return :kept if variant.kept || variant.linked
      return :not_stocked unless variant.tracked && variant.stocked
      return :not_there unless variant.on_hand == row.on_hand_new

      :cells unless Csv.writable?(handle: variant.handle, title: variant.title, sku: variant.sku, options: variant.options, location: reading.location_name)
    end

    def back(variant, row)
      Plan::Row.new(
        shopify_product_id: variant.product_id, shopify_variant_id: variant.variant_id, handle: variant.handle, product_title: variant.title, options: variant.options, sku: variant.sku,
        free_units: nil, available: variant.available, committed: variant.committed, unavailable: variant.unavailable, on_hand_current: variant.on_hand, on_hand_new: row.on_hand_current
      )
    end
  end
end
