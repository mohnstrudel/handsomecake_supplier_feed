module OlderProducts
  # What a model said of the pairs of a product of the shop and a listing
  # (ModelComparison; #165), as the comparison asks it: only while a pair is
  # what the question was about. The title of either, one of the product's
  # first three pictures or the listing's picture changed, or another
  # wording, other content rules or another model: the answer says nothing
  # any more. It reads the database alone and gives no product a class.
  class ModelAnswers
    # products: { a product's ID => what has its title }. shown: gives the listing the catalogue shows by its ID, or nil.
    def initialize(supplier, products:, shown:)
      @supplier = supplier
      @products = products
      @shown = shown
    end

    # The answer about a product and a listing, or nil.
    def of(product_id, card_id) = by_product.fetch(product_id, NONE)[card_id]

    # The products of the shop but this one that the model takes for this listing, however sure of it.
    def products(card_id, but:)
      @by_card ||= by_product.each_with_object({}) { |(id, cards), found| cards.each { |card, answer| (found[card] ||= []) << id if answer.same_statue == "yes" } }
      @by_card.fetch(card_id, []) - [ but ]
    end

    private

    NONE = {}.freeze
    private_constant :NONE

    def by_product
      @by_product ||= begin
        rows = ModelComparison.where(supplier_id: @supplier&.id).order(:id).to_a
        pictures = rows.any? ? ModelQuestions.first_pictures(rows.map(&:shopify_product_id).uniq) : NONE
        rows.each_with_object({}) do |row, found|
          product = @products[row.shopify_product_id]
          card = @shown.call(row.external_id)
          next unless product && card && row.asked_digest == ModelQuestions.question(product, card, pictures[row.shopify_product_id]).digest

          (found[row.shopify_product_id] ||= {})[row.external_id] = row
        end
      end
    end
  end
end
