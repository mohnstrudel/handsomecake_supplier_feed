module Stock
  # What the supplier says about a prepared variant, as far as its stock is
  # concerned (Stock::Supply works it out from the listings behind it).
  #
  # kind:
  #   :can_deliver  the listing takes orders (pre-order or in stock)
  #   :sold_out     the supplier says it is out of stock or states 0 units
  #   :closed       the listing closed or is gone. A fact of its own, so that
  #                 the ledger, the admin interface and the report tell it
  #                 from sold out; the stock rule treats it alike (owner,
  #                 2026-12-11, confirmed 2026-12-13)
  #   :unknown      not read, not read recently, the last reading failed, or
  #                 the supplier says nothing that can be used
  # quantity: the units the supplier states for the variant, nil where it
  #   states none; already shared out where one listing feeds several
  #   variants.
  # read_at: when the oldest of the listings behind the variant was read
  #   successfully, nil when one never was.
  # detail: a sentence for a person.
  # listings: the IDs of the listings (products) whose state decided the
  #   kind.
  # stale: the IDs of the listings that leave the kind unknown only because
  #   their last reading is older than the maximum age: a reading of them
  #   decides the variant. Empty where anything else leaves it unknown, or
  #   it is not unknown.
  # successor_proposed: a successor listing is proposed for the variant's
  #   product (an open row of successor_candidates that holds the stock,
  #   SuccessorCandidate#holds_stock?) while it is sold out or closed;
  #   false otherwise, and always false for a state that delivers or
  #   is unknown. Stock::Policy leaves such a stock alone.
  SupplierState = Data.define(:kind, :quantity, :read_at, :detail, :listings, :stale, :successor_proposed) do
    def initialize(kind:, quantity:, read_at:, detail:, listings: [], stale: [], successor_proposed: false)
      super
    end

    def can_deliver? = kind == :can_deliver
    def sold_out? = kind == :sold_out
    def closed? = kind == :closed
    def unknown? = kind == :unknown

    # A reading of the listing that is younger than `age`.
    def fresh?(now, age) = !read_at.nil? && read_at >= now - age

    def as_json(*) = { "kind" => kind.to_s, "quantity" => quantity, "read_at" => read_at&.utc&.iso8601, "detail" => detail }
  end
end
