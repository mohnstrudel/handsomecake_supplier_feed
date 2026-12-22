require "csv"

module Stock
  module Storemate
    # An uploaded CSV as rows of cells: the size, the encoding, the
    # separator and the header row, for both files (Export, UnlinkedSales).
    # It refuses a file as a whole, with a sentence that names a line or a
    # column this application asks for, and nothing of the file's content:
    # the parser's own message quotes cells, so it is never passed on, also
    # not as the cause of the refusal.
    class Table
      MAX_BYTES = 20.megabytes
      MAX_FIELD = 200_000
      BYTE_ORDER_MARK = "\uFEFF".freeze

      # file: what a form uploads (#size, #read). name: how a sentence calls it.
      def self.open(file, columns:, name: "file")
        raise Refused.new("too_large", "The #{name} is larger than #{MAX_BYTES / 1.megabyte} MB.") if file.size > MAX_BYTES

        new(file.read, columns: columns, name: name)
      end

      def initialize(bytes, columns:, name: "file")
        @name = name
        @columns = columns
        @text = bytes.to_s.dup.force_encoding(Encoding::UTF_8)
        # A NUL is valid UTF-8, and the sign of another encoding.
        refuse("encoding", "The #{name} is not UTF-8 text. Export it again from StoreMate; a spreadsheet program may have saved it in another encoding.") if !@text.valid_encoding? || @text.include?("\0")

        @text = @text.delete_prefix(BYTE_ORDER_MARK)
        @separator = separator
      end

      # Yields each row below the header as { column => cell or nil }, of the
      # columns asked for only, with its line as a spreadsheet numbers it: a
      # line break inside a cell does not count, a blank line does, and is
      # passed over.
      def each_row
        csv = CSV.new(@text, **options(@separator))
        positions = positions_in(csv.shift)
        while (cells = csv.shift)
          yield positions.transform_values { |position| cells[position]&.strip.presence }, csv.lineno unless cells.empty?
        end
      rescue CSV::MalformedCSVError => e
        raise Refused.new("malformed", "The #{@name} is not a readable CSV: line #{e.line_number.to_i}."), cause: nil
      end

      private

      def options(separator) = { col_sep: separator, liberal_parsing: false, max_field_size: MAX_FIELD }

      # A comma, or a semicolon where the header row read with a comma lacks
      # a column and has semicolons, as a spreadsheet program writes it.
      def separator
        return "," if (@columns - names(header(","))).empty?

        @text.each_line.first.to_s.include?(";") ? ";" : ","
      end

      def header(separator)
        CSV.new(@text, **options(separator)).shift
      rescue CSV::MalformedCSVError
        nil
      end

      def names(cells) = Array(cells).map { |cell| cell.to_s.strip.downcase }

      def positions_in(cells)
        found = names(cells)
        missing = @columns - found
        refuse("columns", "These columns are missing#{" in the #{@name}" unless @name == 'file'}: #{missing.join(', ')}. The export may have changed.") if missing.any?

        @columns.index_with { |column| found.index(column) }
      end

      def refuse(code, message) = raise(Refused.new(code, message))
    end
  end
end
