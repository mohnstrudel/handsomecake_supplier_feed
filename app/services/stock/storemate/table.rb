require "csv"

module Stock
  module Storemate
    # An uploaded CSV as rows of cells: the size, the encoding, the
    # separator and the header row, for both files (Export, UnlinkedSales).
    # It refuses a file as a whole, with a sentence that names a line or a
    # column this application asks for, and nothing of the file's content:
    # the parser's own message quotes cells, so it is never passed on, also
    # not as the cause of the refusal.
    #
    # The parser builds a row as a whole, whatever its size: a file of
    # separators alone would take many times its own memory. So every row is
    # measured in the text before the parser sees it (#measure).
    class Table
      MAX_BYTES = 20.megabytes
      MAX_FIELD = 200_000
      MAX_COLUMNS = 200
      # A row with its line breaks, in bytes.
      MAX_ROW = 1.megabyte
      # Rows, the header and blank lines among them.
      MAX_ROWS = 50_000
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
        @line_end = @text[/\r\n|\n|\r/] || "\n"
        measure(",;", rows: 1)
        @separator = separator
        measure(@separator)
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

      def options(separator) = { col_sep: separator, row_sep: @line_end, liberal_parsing: false, max_field_size: MAX_FIELD }

      # Refuses a row that is too long or has too many columns, and too many
      # rows, without building one. A line whose quotes are open goes on in
      # the next. separators: the characters that part two cells. rows: how
      # many are measured, all without it.
      def measure(separators, rows: nil)
        row = 1
        bytes = parted = 0
        quoted = false
        @text.each_line(@line_end) do |line|
          refuse("too_long", "The #{@name} cannot be read: line #{row} is longer than #{MAX_ROW / 1.megabyte} MB.") if (bytes += line.bytesize) > MAX_ROW
          refuse("too_wide", "The #{@name} cannot be read: line #{row} has more than #{MAX_COLUMNS} columns.") if (parted += outside_quotes(line, separators, quoted)) >= MAX_COLUMNS

          quoted = !quoted if line.count('"').odd?
          next if quoted
          return if row == rows

          refuse("too_many", "The #{@name} has more than #{MAX_ROWS.to_fs(:delimited)} lines.") if (row += 1) > MAX_ROWS + 1
          bytes = parted = 0
        end
      end

      def outside_quotes(line, separators, quoted)
        return 0 if line.count(separators).zero?

        line.split('"', -1).each_with_index.sum { |part, index| index.even? == quoted ? 0 : part.count(separators) }
      end

      # A comma, or a semicolon where the header row read with a comma lacks
      # a column and has semicolons, as a spreadsheet program writes it.
      def separator
        return "," if (@columns - names(header(","))).empty?

        @text.each_line(@line_end).first.to_s.include?(";") ? ";" : ","
      end

      def header(separator)
        CSV.new(@text, **options(separator)).shift
      rescue CSV::MalformedCSVError
        nil
      end

      def names(cells) = Array(cells).map { |cell| cell.to_s.strip.downcase }

      # A column that is read stands in the header once: of two, nobody can
      # say which one is meant.
      def positions_in(cells)
        found = names(cells)
        missing = @columns - found
        refuse("columns", "These columns are missing#{where}: #{missing.join(', ')}. The export may have changed.") if missing.any?
        repeated = @columns.select { |column| found.count(column) > 1 }
        refuse("columns", "These columns stand more than once#{where}: #{repeated.join(', ')}. The export may have changed.") if repeated.any?

        @columns.index_with { |column| found.index(column) }
      end

      def where = (" in the #{@name}" unless @name == "file")

      def refuse(code, message) = raise(Refused.new(code, message))
    end
  end
end
