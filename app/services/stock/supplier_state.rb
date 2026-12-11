module Stock
  # What the supplier says about a prepared variant, as far as its stock is
  # concerned (Stock::Supply works it out from the listings behind it).
  #
  # kind:
  #   :can_deliver  the listing takes orders (pre-order or in stock)
  #   :sold_out     the supplier says it is out of stock or states 0 units,
  #                 or a person said a closed listing is sold out
  #   :closed       the listing closed or is gone: not the same as sold out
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
  SupplierState = Data.define(:kind, :quantity, :read_at, :detail, :listings, :stale) do
    def initialize(kind:, quantity:, read_at:, detail:, listings: [], stale: [])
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
