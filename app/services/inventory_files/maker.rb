module InventoryFiles
  # The one writer of a file for Shopify's inventory import (#51;
  # docs/SHOPIFY.md, "The stock file"): inventory_files with its rows, and a
  # person's word that they looked at what the code cannot assign
  # (inventory_confirmations), and the columns of the shop's own export
  # (inventory_headers). Nothing else: no stock, no link, no push, no
  # job, no request. The file is a row here until a person downloads it.
  #
  # Every condition is checked when the file is made, not when a page is
  # shown, and all of it under one reading: the reading and what
  # StoreMate says are held while the file is worked out, and so are the decisions about the
  # older products. #text checks everything once more when the file is
  # downloaded: a file whose rows would be others by now is not given out.
  class Maker
    # One file at a time, and no decision about an older product meanwhile (pg_advisory_xact_lock).
    LOCK = OlderProducts::Decisions::LOCK

    # list: gives the page's list of the shop's inventory, read anew each time (Admin::InventoryList, handed in).
    def initialize(by:, list:, now: Time.current)
      raise ArgumentError, "Say who makes the file." if by.blank?

      @by = by.to_s
      @list = list
      @now = now
    end

    # The file with the rows of one product: the try.
    def one_product(product_id)
      held do |plan|
        refuse!(plan.blockers)
        rows = plan.rows_of(product_id)
        refuse!([ :product_not_there ]) if rows.empty?
        store("one_product", plan, rows, upload: plan.upload, beside: plan.beside.select { |entry| entry.variant.product_id == product_id }.map(&:reason).tally)
      end
    end

    def whole
      held do |plan|
        refuse!(plan.whole_blockers)
        rows, postponed = plan.file_rows
        refuse!([ :nothing_to_set ]) if rows.empty?
        store("whole", plan, rows, upload: plan.upload, beside: plan.beside.map(&:reason).tally, postponed: postponed)
      end
    end

    # The file that puts back what was there before another one.
    def reverse(file)
      locked do
        back = Reversal.new(list: hold(@list.call), file: file, now: @now)
        refuse!(back.blockers)
        refuse!([ :nothing_to_put_back ]) if back.rows.empty?
        store("reverse", back, back.rows, beside: back.left_out, reverse_of: file)
      end
    end

    # The person looked at all the page showed (its digest): kept only where that is still all there is.
    def confirm(kind, digest:)
      raise ArgumentError, "Units are looked at page by page (#confirm_units)." if kind == "units"

      look(kind) { |shown| shown if self.class.digest(shown) == digest }
    end

    # The person looked at one page of the units without a product: kept is
    # what that page showed (a digest per entry) and nothing else, and
    # nothing where one of them is another by now.
    def confirm_units(digests)
      look("units") do |shown|
        seen = shown.select { |entry| digests.include?(self.class.digest([ entry ])) }
        seen if digests.size.between?(1, InventoryConfirmation::PAGE) && seen.size == digests.uniq.size
      end
    end

    # The first line of the shop's own export: kept with who and when, and only where it is one (Header.read).
    def save_header(text)
      InventoryHeader.create!(names: Header.read(text).names, saved_by: @by).tap { EventLog.info("inventory.header_saved", header: it.id, columns: it.names.size) }
    end

    # The text of a file, where each of its rows is what would be written now.
    def text(file)
      now = @list.call
      plan = file.reverse? ? Reversal.new(list: now, file: file.reverse_of, now: @now) : Plan.new(list: now, now: @now)
      refuse!(file.whole? ? plan.whole_blockers : plan.blockers)
      rows = file.rows.to_a
      current = plan.rows.to_h { |row| [ row.shopify_variant_id, said(row) ] }
      refuse!([ :file_out_of_date ]) unless plan.header.columns == file.header.columns && plan.reading.location_name == file.location_name && file.format == Csv::FORMAT && rows.all? { |row| current[row.shopify_variant_id] == said(row) }

      Csv.generate(rows, location: file.location_name, columns: file.header.columns)
    end

    def self.digest(shown) = Digest::SHA256.hexdigest(JSON.generate(shown.map { |entry| entry.sort.to_h }))[0, 24]

    private

    # What a row writes into the file.
    def said(row) = [ row.handle, row.product_title, row.options, row.sku, row.unavailable, row.committed, row.available, row.on_hand_current, row.on_hand_new ]

    # Nothing is looked at before the shop was read completely: what no product is found for is not known then.
    def look(kind)
      held do |plan|
        refuse!(plan.blockers & %i[no_reading reading_partly])
        seen = yield plan.shown(kind)
        refuse!([ :shown_changed ]) if seen.blank?
        InventoryConfirmation.create!(kind: kind, shown: seen, shown_count: seen.size, confirmed_by: @by)
      end
    end

    def held
      locked do
        plan = Plan.new(list: hold(@list.call), holdings: held_holdings, now: @now)
        yield plan
      end
    end

    def locked
      ApplicationRecord.transaction do
        ApplicationRecord.connection.execute("SELECT pg_advisory_xact_lock(#{LOCK.join(', ')})")
        yield
      end
    end

    # The next reading takes the variants of this one away, and the next export or reading of StoreMate its purchases: neither while the file is worked out.
    def hold(list)
      refuse!([ :reading_replaced ]) if list.reading && !list.reading.lock!("FOR SHARE").complete?
      list
    end

    def held_holdings
      upload = StoremateUpload.in_force or return
      refuse!([ :upload_partly ]) unless upload.lock!("FOR SHARE").stands?
      Stock::Storemate::Holdings.new(upload)
    end

    def store(kind, plan, rows, beside:, upload: nil, reverse_of: nil, postponed: 0)
      list = plan.list
      reading = list.reading
      # The check is about the latest file only.
      InventoryFile.awaited.update_all(others: nil)
      inside = rows.to_set(&:shopify_variant_id)
      others = list.variants.reject { |variant| inside.include?(variant.variant_id) }.to_h { |variant| [ variant.variant_id[/\d+\z/], variant.on_hand ] }
      file = InventoryFile.create!(
        kind: kind, made_by: @by, shop_domain: reading.shop_domain, format: Csv::FORMAT, reading: reading, header: plan.header, storemate_upload: upload, units_known_until: upload&.known_until, reverse_of: reverse_of,
        location_id: reading.location_id, location_name: reading.location_name, rows_count: rows.size, beside: beside, postponed: postponed, others: others
      )
      rows.each_slice(500) { |slice| InventoryFileRow.insert_all!(slice.map { |row| row.to_h.merge(inventory_file_id: file.id) }) }
      TableStatistics.refresh!(InventoryFileRow)
      EventLog.info("inventory.file_made", file: file.id, kind: kind, rows: rows.size, products: rows.map(&:shopify_product_id).uniq.size)
      file
    end

    def refuse!(codes)
      raise Refused.new(codes) if codes.any?
    end
  end
end
