module InventoryFiles
  # What a reading of the shop says about the file made before it (#51;
  # docs/SHOPIFY.md, "The stock file"): for each row whether the shop has
  # the number the file said, and which other variants have another number
  # than when the file was made. Called by the job that kept the reading; it
  # writes the check's columns of inventory_files and inventory_file_rows
  # and nothing else.
  #
  # Only the latest file is checked, and only against readings that were
  # started after it was made. A row that was once found as the file said
  # stays so: what is sold and shipped later is no fault of the import. Once
  # every row was, the check is over.
  class Check
    def self.after?(reading, file) = reading.started_at.present? && reading.started_at > file.created_at
    def self.same_place?(reading, file) = [ reading.shop_domain, reading.location_id ] == [ file.shop_domain, file.location_id ]

    # list: the page's list of the reading that was just kept.
    def self.note!(list, now: Time.current)
      reading = list.reading or return
      InventoryFile.awaited.recent.select { |file| after?(reading, file) && same_place?(reading, file) }.each { |file| new(file, list, now: now).note! }
    end

    def initialize(file, list, now: Time.current)
      @file = file
      @list = list
      @now = now
    end

    def note!
      @file.with_lock do
        next unless @file.awaited?

        @file.rows.where("outcome IS DISTINCT FROM 'as_said'").find_each { |row| note_row(row) }
        changed = others_changed
        @file.update!(
          checked_reading: @list.reading, checked_at: @now, others_changed_count: changed.size, others_changed: changed.first(InventoryFile::CHANGED_LISTED),
          others: (@file.others unless @file.reload.as_said?)
        )
      end
      EventLog.info("inventory.file_checked", file: @file.id, reading: @list.reading.id, rows: @file.outcomes.transform_keys(&:to_s), others_changed: @file.others_changed_count)
    end

    private

    def variants = @variants ||= @list.variants.index_by(&:variant_id)

    def note_row(row)
      variant = variants[row.shopify_variant_id]
      row.update!(outcome: outcome(row, variant), on_hand_read: variant&.on_hand, available_read: variant&.available, committed_read: variant&.committed)
    end

    # As the file said: its number on hand, and of it as much available as
    # follows, less what was ordered since. An order moves a unit from
    # available to committed, so their sum stays.
    def outcome(row, variant)
      return "gone" unless variant
      return "as_said" if variant.on_hand == row.on_hand_new && variant.available + variant.committed == row.on_hand_new - row.unavailable

      variant.on_hand == row.on_hand_current ? "not_changed" : "other"
    end

    # Every variant that was in the shop when the file was made, is not in
    # it, and has another number on hand now: by their titles, those that are gone last.
    def others_changed
      changed = @file.others.filter_map do |number, before|
        variant = variants["gid://shopify/ProductVariant/#{number}"]
        next if variant && variant.on_hand == before

        { "variant" => number, "product" => variant&.product_id&.[](/\d+\z/), "title" => variant&.title, "options" => variant&.option_values, "sku" => variant&.sku,
          "before" => before, "now" => variant&.on_hand, "gone" => variant.nil?, "kept" => variant&.kept == true }
      end
      changed.sort_by { |entry| [ entry["gone"] ? 1 : 0, entry["title"].to_s.downcase, entry["variant"].to_i ] }
    end
  end
end
