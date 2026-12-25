module Admin
  # What a page of "Shop inventory" with one button for its ticked products
  # sends ("Take in for the stock", "Take the stock over"): the signature
  # each ticked row was shown with, and a text per variant. What does not
  # have that form counts as not sent.
  module TickedRows
    # The rows of a page, and the most one request is about.
    PER_PAGE = 50
    NOTHING = "Nothing was ticked, so nothing was done.".freeze

    private

    # { the shop's ID of a product => the signature its row had }, of the ticked rows of a page.
    def seen
      ticked = numbered_param(:take).select { |_, value| value == "1" }.keys
      numbered_param(:seen).slice(*ticked).first(PER_PAGE).to_h.transform_keys { |number| ShopProduct.gid(number) }
    end

    # { the shop's ID of a product => { the number of a variant => its text } }
    def per_variant(name)
      given = params[name]
      return {} unless given.is_a?(ActionController::Parameters)

      given.to_unsafe_h.select { |number, texts| number.match?(/\A\d+\z/) && texts.is_a?(Hash) }.to_h { |number, texts| [ ShopProduct.gid(number), numbered(texts) ] }
    end
  end
end
