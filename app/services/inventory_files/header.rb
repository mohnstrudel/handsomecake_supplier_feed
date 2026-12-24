require "csv"

module InventoryFiles
  # The first line of the shop's own inventory export, as a person pasted it
  # (#51; docs/SHOPIFY.md, "The stock file"): which columns it has and how
  # Shopify spells them there. Shopify's help page writes "Option1 Name" and
  # "Option 1 Name", so the file takes the spelling of the shop's export and
  # not one of ours. Pure: it is handed the text and writes nothing.
  #
  # Only a header line is taken: one line, bounded, with every column the
  # file needs, and no cell that is empty or a number, as a row of data has.
  # What is refused is kept nowhere and repeated in no message.
  class Header
    # Shopify's header has some twenty columns of a few words.
    MAX_LENGTH = 2_000
    MAX_NAMES = 60
    MAX_NAME = 80

    # The header a person pasted, or Refused.
    def self.read(text)
      line = text.to_s.delete_prefix("\uFEFF").strip
      raise Refused.new(:header_empty) if line.empty?
      raise Refused.new(:header_lines) if line.match?(/[\r\n\u2028\u2029]/)
      raise Refused.new(:header_long) if line.length > MAX_LENGTH

      header = new(names: cells(line))
      raise Refused.new(:header_missing, missing: header.missing) if header.missing.any?
      raise Refused.new(:header_data) unless header.names_only?

      header
    end

    # Commas as in the file; tabs or semicolons where the line was copied from a spreadsheet program.
    def self.cells(line)
      ::CSV.parse_line(line, col_sep: [ ",", "\t", ";" ].max_by { |sign| line.count(sign) }).map { |cell| cell.to_s.strip }
    rescue ::CSV::MalformedCSVError
      raise Refused.new(:header_data), cause: nil
    end
    private_class_method :cells

    # What two spellings of one column have in common. A cell a spreadsheet program would run is no column's name.
    def self.key(name) = name.match?(Csv::FORMULA) ? "" : name.downcase.gsub(/[^a-z0-9]/, "")

    attr_reader :names

    def initialize(names:)
      @names = names
    end

    # The columns the file has, in its own order: { our name => the export's spelling }.
    def columns
      @columns ||= names.group_by { |name| self.class.key(name) }.then { |spelled| Csv::HEADERS.index_with { |name| spelled[self.class.key(name)]&.first }.compact }
    end

    def missing = Csv::NEEDED - columns.keys
    # The columns of the export the file does not have.
    def left_out = names - columns.values

    # Neither a row of data nor two lines run into one: each name once, none empty, none a number, none too long.
    def names_only?
      keys = names.map { |name| self.class.key(name) }
      names.size <= MAX_NAMES && keys.none?(&:empty?) && keys.uniq.size == keys.size && names.none? { |name| name.length > MAX_NAME || name.match?(/\A[\d.,-]+\z/) }
    end
  end
end
