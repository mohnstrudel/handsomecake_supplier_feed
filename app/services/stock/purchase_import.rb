require "csv"

module Stock
  # Purchases from a file, until StoreMate is connected (bin/rails
  # stock:purchases FILE=…). A dry run unless told to write; then every new
  # row is recorded through Imports::Decisions, like one entered in the
  # admin interface, with the source "file".
  #
  # The file is a CSV with a header row, or a JSON array of objects. A row
  # names
  #
  # * the variant: shopify_variant_id (the shop's number or its gid; in
  #   StoreMate the variant's shopify_id), or else its sku, which is used
  #   only when exactly one variant the import knows has it;
  # * quantity (or amount): whole units above 0;
  # * purchased_on (or purchase_date, date): YYYY-MM-DD;
  # * reference (or order_reference): the order's number. It is required: it
  #   is what makes reading the same file twice record nothing twice.
  #
  # Nothing is guessed: a row whose variant is not known, or not known
  # unambiguously, is reported and left out.
  #
  # StoreMate's own purchases export is not for this: it is counted unit by
  # unit, on the page "Purchases" (Stock::Storemate), and refused here.
  class PurchaseImport
    Row = Data.define(:line, :shop_variant, :quantity, :purchased_on, :reference, :status, :detail) do
      def new? = status == "new"
    end

    COLUMNS = {
      variant: %w[shopify_variant_id shopify_id],
      sku: %w[sku],
      quantity: %w[quantity amount],
      date: %w[purchased_on purchase_date date],
      reference: %w[reference order_reference]
    }.freeze
    STATUSES = {
      "new" => "to be recorded",
      "recorded" => "recorded already",
      "conflict" => "recorded already with other numbers: void that one first",
      "unmatched" => "no variant the import knows",
      "invalid" => "not readable",
      "written" => "recorded",
      "failed" => "not recorded"
    }.freeze

    STOREMATE_EXPORT = "This is StoreMate's export. Upload it under Synchronisation → Purchases: it is counted unit by unit there.".freeze

    def self.read(path) = new(File.read(path), format: File.extname(path).delete_prefix(".").downcase)

    def initialize(text, format: "csv")
      @records = parse(text, format)
    end

    # What the file would record; nothing is written.
    def rows
      seen = {}
      @records.each_with_index.map do |record, index|
        row = check(record, index + 2)
        if row.new?
          key = [ row.shop_variant.id, row.reference ]
          row = row.with(status: seen[key] == [ row.quantity, row.purchased_on ] ? "recorded" : "conflict", detail: "the file names the reference twice") if seen.key?(key)
          seen[key] ||= [ row.quantity, row.purchased_on ]
        end
        row
      end
    end

    # Records every new row. Returns the rows with what became of them.
    def write!(by:)
      rows.map do |row|
        next row unless row.new?

        prepared = row.shop_variant.prepared_variant.prepared_product
        recorded = Imports::Decisions.new(prepared, by: by).record_purchase(row.shop_variant, quantity: row.quantity, purchased_on: row.purchased_on, reference: row.reference, source: "file")
        row.with(status: recorded ? "written" : "recorded")
      rescue Imports::Error => e
        row.with(status: "failed", detail: e.message)
      end
    end

    private

    def parse(text, format)
      raise ArgumentError, STOREMATE_EXPORT if format != "json" && storemate_export?(text)

      records = format == "json" ? JSON.parse(text) : CSV.parse(text.to_s.delete_prefix("﻿"), headers: true).map(&:to_h)
      raise ArgumentError, "The file holds no list of purchases." unless records.is_a?(Array) && records.all?(Hash)

      records.map { |record| record.transform_keys { |key| key.to_s.strip.downcase } }
    rescue JSON::ParserError, CSV::MalformedCSVError => e
      raise ArgumentError, "The file cannot be read: #{e.message.truncate(120)}"
    end

    # By the header row alone, before the file is parsed: a parser's message
    # may quote a cell, and that export holds customers' data.
    def storemate_export?(text)
      header = text.to_s.b.delete_prefix("\uFEFF".b).each_line.first.to_s.downcase
      (%w[purchase_id units] - header.split(/[,;]/).map { |name| name.delete('"').strip }).empty?
    end

    def value(record, kind) = COLUMNS.fetch(kind).filter_map { |name| record[name].to_s.strip.presence }.first

    def check(record, line)
      quantity = value(record, :quantity)
      date = value(record, :date)
      reference = value(record, :reference)
      problem = if quantity.nil? || !quantity.match?(/\A\d+\z/) || quantity.to_i.zero? then "quantity #{quantity.inspect} is not a whole number above 0"
      elsif date.nil? || !(parsed = day(date)) then "date #{date.inspect} is not YYYY-MM-DD"
      elsif parsed > FeedSettings.business_day then "date #{date} is in the future"
      elsif reference.nil? then "no reference: without one the same purchase could be recorded twice"
      end
      return row(line, nil, quantity, date, reference, "invalid", problem) if problem

      variant, unmatched = variant_of(record)
      return row(line, nil, quantity.to_i, parsed, reference, "unmatched", unmatched) if variant.nil?

      standing = variant.purchases.standing.find_by(source: "file", reference: reference)
      status = if standing.nil? then "new"
      elsif standing.quantity == quantity.to_i && standing.purchased_on == parsed then "recorded"
      else "conflict"
      end
      detail = status == "new" && !variant.counts_from?(parsed) ? "kept, and not counted: dated before the variant's stock was taken over" : nil
      row(line, variant, quantity.to_i, parsed, reference, status, detail)
    end

    def variant_of(record)
      id = value(record, :variant)
      sku = value(record, :sku)
      if id
        gid = id.match?(/\A\d+\z/) ? "gid://shopify/ProductVariant/#{id}" : id
        variant = ShopVariant.find_by(shopify_variant_id: gid) or return [ nil, "no variant #{gid} is known" ]
        return [ nil, "#{gid} has the SKU #{variant.sku.inspect}, not #{sku.inspect}" ] if sku && variant.sku.present? && !variant.sku.casecmp?(sku)

        return [ variant, nil ]
      end
      return [ nil, "neither shopify_variant_id nor sku" ] if sku.nil?

      found = ShopVariant.where("lower(sku) = ?", sku.downcase).to_a
      found.one? ? [ found.first, nil ] : [ nil, found.empty? ? "no variant with the SKU #{sku} is known" : "#{found.size} variants have the SKU #{sku}" ]
    end

    def day(text)
      Date.iso8601(text[/\A\d{4}-\d{2}-\d{2}/].to_s)
    rescue Date::Error
      nil
    end

    def row(line, variant, quantity, date, reference, status, detail)
      Row.new(line: line, shop_variant: variant, quantity: quantity, purchased_on: date, reference: reference, status: status, detail: detail)
    end
  end
end
