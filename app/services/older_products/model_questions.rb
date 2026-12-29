module OlderProducts
  # What a model can be asked about the products that need clarification
  # (#165; docs/AI.md, "The statue comparison"): one question for a product
  # and a listing beside it. Worked out from the comparison and the stored
  # pictures; it asks nobody and writes nothing.
  #
  # A pair is one where
  #   * the code left the product open: it needs clarification, no person
  #     has decided about it, and the catalogue has a basis;
  #   * every picture of the product was read or cannot be, and one of its
  #     first three was; and the picture the listing shows now was read;
  #   * the listing is one of the CARDS nearest the product
  #     (Classes#candidates: those that fit first);
  #   * the same question was not answered before (ModelComparison.digest_of).
  class ModelQuestions
    # So many listings of a product are asked about. Beside most stand one or two. An answer settles a product only where every listing beside it was asked about.
    CARDS = 6
    # What a question costs on average, and the content review of the
    # pictures of one product with its listings, in USD, as measured with
    # some dozens of pairs: a contact sheet, 0.0006, and 0.0002 for the closer
    # looks at single pictures it could not decide about, the stronger model's
    # among them. For the estimate on the page alone: the ceiling rests on
    # what is recorded.
    PAIR_COST = BigDecimal("0.0021")
    REVIEW_COST = BigDecimal("0.0008")

    # Everything the model is asked about, and nothing else.
    Question = Data.define(:shopify_product_id, :external_id, :product_title, :card_title, :product_pictures, :card_picture) do
      def digest = ModelComparison.digest_of(*to_h.values)
    end

    # The questions of one product. on_offer: whether customers can buy a unit of it.
    Product = Data.define(:id, :on_offer, :questions)

    # { a product's ID => the addresses of its first pictures in the shop's order }, those at the shop's own picture server.
    def self.first_pictures(product_ids)
      ShopPicture.where(shopify_product_id: product_ids).order(:shopify_product_id, :position).pluck(:shopify_product_id, :url)
                 .each_with_object(Hash.new([].freeze)) do |(id, url), found|
        found[id] = [] unless found.key?(id)
        found[id] << url if found[id].size < Ai::Tasks::CompareStatue::MAX_IMAGES && Images::SmallFile.at_the_shop?(url)
      end
    end

    def self.question(product, card, pictures)
      Question.new(shopify_product_id: product.id, external_id: card.external_id, product_title: product.title, card_title: card.title.to_s, product_pictures: pictures, card_picture: card.thumbnail_url.to_s)
    end

    # ids: the compared products in the order they are asked about. on_offer: those of them with units customers can buy.
    def initialize(comparison, ids:, on_offer:)
      @comparison = comparison
      @ids = ids
      @on_offer = on_offer
    end

    # The products there is a question about, in their order.
    def products
      @products ||= begin
        open = @ids.filter_map { |id| @comparison[id] }.select { |verdict| verdict.open_to_the_model? }
        pictures = self.class.first_pictures(open.map { |verdict| verdict.product.id })
        asked = asked_before(open.map { |verdict| verdict.product.id })
        open.filter_map do |verdict|
          product = verdict.product
          own = pictures[product.id]
          next if own.empty? || own.none? { |url| read[url] }

          questions = verdict.candidates.first(CARDS).select { |card| read_card?(card) }.map { |card| self.class.question(product, card, own) }
          questions.reject! { |question| asked.include?(question.digest) }
          Product.new(id: product.id, on_offer: @on_offer.include?(product.id), questions: questions) if questions.any?
        end
      end
    end

    def size = products.sum { |product| product.questions.size }
    def size_on_offer = products.select(&:on_offer).sum { |product| product.questions.size }
    # In USD, on average.
    def estimate = (size * PAIR_COST) + (products.size * REVIEW_COST)

    private

    def asked_before(ids) = ModelComparison.where(shopify_product_id: ids).pluck(:asked_digest).to_set

    # { the address of a picture of the shop => true }, of those that were read.
    def read = @read ||= ShopPicture.where(SamePictures::CURRENT).pluck(:url).index_with(true)

    def read_card?(card) = card.title.present? && (@read_cards ||= CardPicture.where(supplier_id: @comparison.catalogue.supplier&.id).where(SamePictures::CURRENT).pluck(:external_id, :url).to_set).include?([ card.external_id, card.thumbnail_url ])
  end
end
