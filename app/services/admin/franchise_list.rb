module Admin
  # What the page "Franchises" reads, from the database alone: the
  # directory; from the latest reading of the shop's references the entry
  # of each franchise, the category the shop's own products of it agree on,
  # the categories a person may choose from and the entries with a similar
  # name; and the latest attempt to create a franchise's entry (#115). It
  # asks nothing of the shop and writes nothing.
  class FranchiseList
    # entry: the shop's entry (a ShopReference), nil where the reading has
    # none. shop_category: what more than half of the shop's products of
    # the franchise carry; it comes before a person's category. similar:
    # the shop's entries with a similar name ([{ "id", "name" }]), for a
    # franchise without an entry. push: its latest attempt (FranchisePush).
    Row = Data.define(:franchise, :products, :entry, :shop_category, :similar, :push) do
      # What a product of the franchise gets, and whose word it is.
      def category = shop_category || franchise.category.presence
      # The franchise has its entry: by its link, or by its name in the reading.
      def in_shop? = franchise.shopify_metaobject_id.present? || entry.present?
      # An attempt is waiting for its job, or being worked on.
      def pending? = push&.pending? == true
      # The latest attempt ended, or was dropped, without an entry.
      def tried? = !push.nil? && !pending? && !push.in_shop?
    end

    attr_reader :categories, :domain

    def initialize(references: Shopify::References.new)
      @references = references
      @categories = references.categories
      @domain = FeedSettings.shopify_shop_domain
    end

    # Whether the shop's references were read at all: without a reading
    # nothing is known of the shop's entries or its categories.
    def read? = !@references.empty?

    # Why the page creates no entry now, as a sentence; nil where it does.
    # The switch is the owner's, as for every push from the admin interface.
    def not_creating
      return "Pushes from the admin interface are not released (SHOPIFY_ADMIN_PUSH_ENABLED, an owner switch on the settings page)" unless FeedSettings.shopify_admin_push_enabled?

      "Shopify is not configured" unless FeedSettings.shopify_configured?
    end

    def creates? = not_creating.nil?
    def pending? = rows.any?(&:pending?)

    # Proposed franchises first: they hold their products back. Then the
    # confirmed ones the shop has no entry for, which stop every push of
    # their products.
    def rows
      @rows ||= begin
        franchises = Franchise.includes(:aliases, :characters).to_a
        products = PreparedProduct.where.not(franchise_id: nil).group(:franchise_id).count
        pushes = FranchisePush.latest_by_franchise(franchises.map(&:id))
        franchises.map { |franchise| row(franchise, products[franchise.id].to_i, pushes[franchise.id]) }
                  .sort_by { |row| [ place(row), row.franchise.name.downcase ] }
      end
    end

    def find(franchise) = rows.detect { |found| found.franchise.id == franchise.id }

    private

    def row(franchise, products, push)
      entry = @references.franchise_entry(franchise)
      in_shop = franchise.shopify_metaobject_id.present? || entry.present?
      Row.new(franchise: franchise, products: products, entry: entry, shop_category: entry&.data&.dig("category").presence,
              similar: in_shop ? [] : similar_to(franchise, push), push: push)
    end

    def place(row)
      return 0 if row.franchise.proposed?

      row.in_shop? ? 2 : 1
    end

    # The shop's entries with a similar name: those of the latest reading,
    # and those the latest attempt's own reading found, which the stored
    # reading may lack. Naming them is what lets the next attempt pass.
    def similar_to(franchise, push)
      names = [ franchise.name, franchise.official_name ].compact
      stored = shop_entries.select { |entry| names.any? { |name| Franchises::Similarity.similar?(name, entry.name) } }.map { |entry| { "id" => entry.shop_id, "name" => entry.name } }
      (stored + Array(push&.similar_entries).grep(Hash).map { |entry| entry.slice("id", "name") }).uniq { |entry| entry["id"] }
    end

    def shop_entries = @shop_entries ||= @references.entries(@references.franchise_type)
  end
end
