module Imports
  # Main or side (#121; owner, 2026-12-23: "Ja, so eine Einstellung pro
  # Franchise finde ich gut."): whether a prepared product is one of the
  # shop's main products or a side product, and whose word that is. The one
  # reader: nothing else works it out.
  #
  # A person says of each franchise which it is (the page "Franchises",
  # Franchises::Directory#sort), and may set one product apart from its
  # franchise (Imports::Decisions#set_standing). A franchise nobody sorted,
  # and a product without a franchise, count as side. No model, count, title
  # or character decides it; the number of products the shop has of a
  # franchise only preselects the form (.proposal).
  #
  # It is in no step's input, is never sent to the shop and reaches neither
  # the API, the feeds nor the MCP endpoint.
  #
  #   Imports::Standing.of(prepared)        # => Reading(value: "side", basis: "not_sorted")
  #   Imports::Standing.of(prepared).main?
  #   Imports::Standing.follows(franchise)  # what its products count as without a word of their own
  module Standing
    MAIN = "main".freeze
    SIDE = "side".freeze
    VALUES = [ MAIN, SIDE ].freeze
    # How many products of a franchise the shop has before the form of the
    # page "Franchises" preselects main for a franchise nobody sorted. A hint
    # only: it is stored nowhere and decides nothing.
    PROPOSE_MAIN_FROM = 5
    # Whose word a reading is: the product's (a person set it apart), its
    # franchise's (a person sorted it), or nobody's: the franchise is not
    # sorted, or the product has none. Both count as side.
    BASES = %w[product franchise not_sorted no_franchise].freeze

    Reading = Data.define(:value, :basis) do
      def main? = value == MAIN
      def side? = value == SIDE
      # Nobody said it: the product counts as side until a person sorts its
      # franchise or sets the product apart.
      def unsaid? = %w[not_sorted no_franchise].include?(basis)
    end

    module_function

    def of(prepared)
      return Reading.new(value: prepared.standing, basis: "product") if VALUES.include?(prepared.standing)

      follows(prepared.franchise)
    end

    # What a product of the franchise counts as while no person set it apart.
    def follows(franchise)
      return Reading.new(value: SIDE, basis: "no_franchise") unless franchise

      VALUES.include?(franchise.standing) ? Reading.new(value: franchise.standing, basis: "franchise") : Reading.new(value: SIDE, basis: "not_sorted")
    end

    # Whether a franchise is main: until a person said so of one, there is
    # nothing a side product keeps a distance to.
    def any_main? = Franchise.where(standing: MAIN).exists?

    # What the form preselects for a franchise nobody sorted, from the number
    # of products the shop has of it by the latest reading.
    def proposal(shop_products) = shop_products.to_i >= PROPOSE_MAIN_FROM ? MAIN : SIDE
  end
end
