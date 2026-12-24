module InventoryFiles
  # The one writer of a file for Shopify's inventory import (#51;
  # docs/SHOPIFY.md, "The stock file"): inventory_files with its rows, and a
  # person's word that they looked at what the code cannot assign
  # (inventory_confirmations). Nothing else: no stock, no link, no push, no
  # job, no request. The file is a row here until a person downloads it.
  #
  # Every condition is checked when the file is made, not when a page is
  # shown, and all of it under one reading: the reading and the export are
  # held while the file is worked out, and so are the decisions about the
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
        store("one_product", plan.list, rows, upload: plan.upload, beside: plan.beside.select { |entry| entry.variant.product_id == product_id }.map(&:reason).tally)
      end
    end

    def whole
      held do |plan|
        refuse!(plan.whole_blockers)
        rows, postponed = plan.file_rows
        refuse!([ :nothing_to_set ]) if rows.empty?
        store("whole", plan.list, rows, upload: plan.upload, beside: plan.beside.map(&:reason).tally, postponed: postponed)
      end
    end

    # The file that puts back what was there before another one.
    def reverse(file)
      locked do
        back = Reversal.new(list: hold(@list.call), file: file, now: @now)
        refuse!(back.blockers)
        refuse!([ :nothing_to_put_back ]) if back.rows.empty?
        store("reverse", back.list, back.rows, beside: back.left_out, reverse_of: file)
      end
    end

    # The person looked at what the page showed (its digest): kept only where that is still all there is.
    def confirm(kind, digest:)
      held do |plan|
        shown = plan.shown(kind)
        refuse!([ :shown_changed ]) if shown.blank? || self.class.digest(shown) != digest
        InventoryConfirmation.create!(kind: kind, shown: shown, shown_count: shown.size, confirmed_by: @by)
      end
    end

    # The text of a file, where each of its rows is what would be written now.
    def text(file)
      now = @list.call
      plan = file.reverse? ? Reversal.new(list: now, file: file.reverse_of, now: @now) : Plan.new(list: now, now: @now)
      refuse!(file.whole? ? plan.whole_blockers : plan.blockers)
      rows = file.rows.to_a
      current = plan.rows.to_h { |row| [ row.shopify_variant_id, said(row) ] }
      refuse!([ :file_out_of_date ]) unless plan.reading.location_name == file.location_name && file.format == Csv::FORMAT && rows.all? { |row| current[row.shopify_variant_id] == said(row) }

      Csv.generate(rows, location: file.location_name)
    end

    def self.digest(shown) = Digest::SHA256.hexdigest(JSON.generate(shown.map { |entry| entry.sort.to_h }))[0, 24]

    private

    # What a row writes into the file.
    def said(row) = [ row.handle, row.product_title, row.options, row.sku, row.unavailable, row.committed, row.available, row.on_hand_current, row.on_hand_new ]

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

    # The next reading takes the variants of this one away, and the next export its purchases: neither while the file is worked out.
    def hold(list)
      refuse!([ :reading_replaced ]) if list.reading && !list.reading.lock!("FOR SHARE").complete?
      list
    end

    def held_holdings
      upload = StoremateUpload.current or return
      refuse!([ :upload_partly ]) unless upload.lock!("FOR SHARE").in_use?
      Stock::Storemate::Holdings.new(upload)
    end

    def store(kind, list, rows, beside:, upload: nil, reverse_of: nil, postponed: 0)
      reading = list.reading
      # The check is about the latest file only.
      InventoryFile.awaited.update_all(others: nil)
      inside = rows.to_set(&:shopify_variant_id)
      others = list.variants.reject { |variant| inside.include?(variant.variant_id) }.to_h { |variant| [ variant.variant_id[/\d+\z/], variant.on_hand ] }
      file = InventoryFile.create!(
        kind: kind, made_by: @by, shop_domain: reading.shop_domain, format: Csv::FORMAT, reading: reading, storemate_upload: upload, reverse_of: reverse_of,
        location_id: reading.location_id, location_name: reading.location_name, rows_count: rows.size, beside: beside, postponed: postponed, others: others
      )
      rows.each_slice(500) { |slice| InventoryFileRow.insert_all!(slice.map { |row| row.to_h.merge(inventory_file_id: file.id) }) }
      EventLog.info("inventory.file_made", file: file.id, kind: kind, rows: rows.size, products: rows.map(&:shopify_product_id).uniq.size)
      file
    end

    def refuse!(codes)
      raise Refused.new(codes) if codes.any?
    end
  end
end
