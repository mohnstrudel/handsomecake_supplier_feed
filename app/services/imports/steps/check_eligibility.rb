module Imports
  module Steps
    # Whether the listing is something the shop sells at all, as far as the
    # listing itself says. Decided before anything is downloaded or a model
    # is asked: an action figure costs nothing.
    class CheckEligibility < Base
      step "eligibility"

      ACTION_FIGURE = /\baction[\s-]*figures?\b/i

      def input
        { "title" => product.original_title, "product_type" => product.product_type, "delisted" => product.delisted? }
      end

      def call
        exclusion = []
        exclusion << reason("supplier_delisted", "The supplier no longer lists the product.") if product.delisted?
        named = [ product.product_type, product.original_title ].compact.find { |text| text.match?(ACTION_FIGURE) }
        exclusion << reason("action_figure", "The listing calls it an action figure: #{named.truncate(160)}") if named
        outcome(exclusion: exclusion)
      end
    end
  end
end
