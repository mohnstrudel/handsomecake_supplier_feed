module Admin
  # What the page "Franchises" reads, from the database alone: the
  # directory, and from the latest reading of the shop's references the
  # entry of each franchise, the category the shop's own products of it
  # agree on, and the categories a person may choose from (#115). It asks
  # nothing of the shop and writes nothing.
  class FranchiseList
    # entry: the shop's entry (a ShopReference), nil where the reading has
    # none. shop_category: what more than half of the shop's products of
    # the franchise carry; it comes before a person's category.
    Row = Data.define(:franchise, :products, :entry, :shop_category) do
      # What a product of the franchise gets, and whose word it is.
      def category = shop_category || franchise.category.presence
    end

    attr_reader :categories

    def initialize(references: Shopify::References.new)
      @references = references
      @categories = references.categories
    end

    # Whether the shop's references were read at all: without a reading
    # nothing is known of the shop's entries or its categories.
    def read? = !@references.empty?

    # Proposed franchises first: they hold their products back.
    def rows
      @rows ||= begin
        products = PreparedProduct.where.not(franchise_id: nil).group(:franchise_id).count
        franchises.map do |franchise|
          entry = @references.franchise_entry(franchise)
          Row.new(franchise: franchise, products: products[franchise.id].to_i, entry: entry, shop_category: entry&.data&.dig("category").presence)
        end
      end
    end

    def row(franchise) = rows.detect { |found| found.franchise.id == franchise.id }

    private

    def franchises
      Franchise.includes(:aliases, :characters).order(Arel.sql("CASE status WHEN 'proposed' THEN 0 ELSE 1 END, lower(name)")).to_a
    end
  end
end
