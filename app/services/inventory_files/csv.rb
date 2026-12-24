require "csv"

module InventoryFiles
  # The text of a file for Shopify's own inventory import (#51;
  # docs/SHOPIFY.md, "The stock file"): one line per variant at the stock
  # location, in the columns of Shopify's format "All states". Pure: it is
  # handed the rows and writes nothing.
  #
  # The columns are named as the shop's own export names them (Header#columns).
  #
  # Shopify finds a variant by its handle, its option values and the
  # location's name, compares "On hand (current)" with the shop, refuses the
  # line where that number has changed, and sets "On hand (new)". The
  # columns marked "not editable" are for the reader.
  #
  # Three of Shopify's columns are left out, because an empty cell of theirs
  # could clear what the shop has and the application does not know it: "Bin
  # name", "HS Code" and "COO". "Incoming" is there and empty: it is not
  # editable and not read.
  #
  # Every cell is written as the shop has it, quotes, line breaks and other
  # scripts included. A cell a spreadsheet program would run as a formula
  # cannot be written that way and be safe, and changing it would make
  # Shopify look for another variant: such a variant is not written
  # (#writable?), and the page names it.
  module Csv
    # Raised with every change of the columns: a try with one product holds for the same columns only (InventoryFile.worked).
    FORMAT = 1
    HEADERS = [
      "Handle", "Title", "Option1 Name", "Option1 Value", "Option2 Name", "Option2 Value", "Option3 Name", "Option3 Value", "SKU", "Location",
      "Incoming (not editable)", "Unavailable (not editable)", "Committed (not editable)", "Available (not editable)", "On hand (current)", "On hand (new)"
    ].freeze
    # What the file cannot do without. The others are for the reader: one the shop's export lacks is left out.
    NEEDED = HEADERS.grep_v(/\(not editable\)/).freeze
    OPTIONS = 3
    # Shopify takes 15 MB. Counted in the smaller megabytes.
    MAX_BYTES = 15_000_000
    # What Excel, LibreOffice and Google Sheets start a formula from, in its
    # full-width form too, also behind spaces and characters that do not show:
    # at the beginning of a cell, and behind a semicolon, a tab or a line
    # break, where a program that splits at those begins another cell.
    FORMULA = /(?:\A|[;\t\r\n])[\s\p{C}\p{Z}]*[=+\-@＝＋－＠]/

    module_function

    # rows: anything that answers as InventoryFileRow does. columns: { our name => the shop's spelling }.
    def generate(rows, location:, columns:) = columns.values.to_csv + rows.map { |row| line(row, location: location, columns: columns) }.join

    def line(row, location:, columns:)
      options = row.options.first(OPTIONS).flat_map { |option| option.values_at("name", "value") }
      options.fill(nil, options.size...(OPTIONS * 2))
      cells = [ row.handle, row.product_title, *options, row.sku, location, nil, row.unavailable, row.committed, row.available, row.on_hand_current, row.on_hand_new ]
      HEADERS.zip(cells).to_h.values_at(*columns.keys).to_csv
    end

    # Whether every text of the variant's line can stand in a cell as it is,
    # and the line has a place for each of its options.
    def writable?(handle:, title:, sku:, options:, location:)
      options.any? && options.size <= OPTIONS && [ handle, title, sku, location, *options.flat_map(&:values) ].none? { |cell| cell.to_s.match?(FORMULA) }
    end
  end
end
