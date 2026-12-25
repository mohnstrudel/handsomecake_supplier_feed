module OlderProducts
  # Takes the stock of the ticked products of the page "Take the stock over"
  # over (#51; docs/SHOPIFY.md, "Taking over many"): each through
  # Imports::Decisions#take_over_stock, under its own lock, with a person's
  # numbers. It writes the import's tables only. What the shop gets follows
  # from the stock rule and is written by a maintenance run: the scheduled
  # run's within its limits, or a person's.
  #
  # A product that is not what the page showed is left alone, and so is one
  # another process is at; the others go on.
  class TakeOverRequests
    # saved: the products taken over (TakeOvers::Row). changed: those that
    # were not what the page showed, by title or by the shop's ID where the
    # page no longer has them. refused: { row => why, as a sentence }.
    Result = Data.define(:saved, :changed, :refused)
    BUSY = "the app was working on it just then. Try again.".freeze
    UNITS = "enter your own units for every variant: a whole number, 0 or more.".freeze

    def initialize(by:, now: Time.current)
      raise ArgumentError, "Say who takes over." if by.blank?

      @by = by.to_s
      @now = now
    end

    # seen: { the shop's ID of a product => the signature its row had }.
    # units: { the shop's ID of a product => { shop_variants.id => what was typed } }.
    def call(seen, units)
      result = Result.new(saved: [], changed: [], refused: {})
      return result if seen.empty?

      rows = TakeOvers.new(now: @now)
      seen.each do |id, signature|
        row = rows[id]
        next result.changed << (row&.title || id) unless row&.ready? && row.signature == signature

        own = own(row, units[id].to_h)
        next result.refused[row] = UNITS if own.nil?

        why = take(row, own, rows.export)
        why ? result.refused[row] = why : result.saved << row
      end
      result
    end

    private

    # { shop_variants.id => units }, or nil where a variant has no usable number.
    def own(row, typed)
      given = row.lines.to_h { |line| [ line.id, typed[line.id.to_s].to_s.strip ] }
      given.transform_values(&:to_i) if given.values.all? { |text| text.match?(/\A\d{1,4}\z/) }
    end

    # Nil once it is done, else why not.
    def take(row, own, export)
      Imports::Decisions.new(row.prepared, by: @by).take_over_stock(own, seen: row.seen, export: export)
      nil
    rescue Imports::Busy
      BUSY
    rescue Imports::Error => e
      e.message
    end
  end
end
