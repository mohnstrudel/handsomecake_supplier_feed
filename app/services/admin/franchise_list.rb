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
    # the franchise carry; it comes before a person's category. spelled:
    # the shop's entries under the official name or a known spelling of a
    # franchise without an entry ([{ "id", "name", "handle" }]): the
    # reading has them and no link was made yet. similar: its entries with
    # a similar name, likewise. gone: the franchise is linked to an entry
    # the latest reading does not have. push: its latest attempt
    # (FranchisePush). shop_products: how many products of the franchise
    # the latest reading of the shop counted (those with a category; nil
    # where the reading has no entry for it, so nothing is known).
    Row = Data.define(:franchise, :products, :entry, :shop_category, :spelled, :similar, :gone, :push, :shop_products) do
      # Main or side (#121). What the form preselects: the person's word,
      # or, while nobody sorted the franchise, a proposal from the number of
      # products the shop has of it. The proposal is a hint and is stored
      # nowhere: until a person saves, the franchise is "not sorted".
      def sorted? = franchise.sorted?
      # The row shows "Confirm": a proposed franchise nothing else settles.
      # Its form asks for the category and for main or side, so the row has
      # no radio buttons of the table's form.
      def confirms? = franchise.proposed? && !in_shop? && !pending? && spelled.empty?
      # Nobody sorted the franchise, and the table's form can: what "Save
      # the sorting" writes a proposal for.
      def to_sort? = !sorted? && !confirms?
      def proposed_standing = Imports::Standing.proposal(shop_products)
      def standing = franchise.standing.presence || proposed_standing
      # What a product of the franchise gets, and whose word it is.
      def category = shop_category || franchise.category.presence
      # The franchise has its entry: by its link, or by its name in the reading.
      def in_shop? = franchise.shopify_metaobject_id.present? || entry.present?
      # An attempt is waiting for its job, or being worked on.
      def pending? = push&.pending? == true
      # The latest attempt ended, or was dropped, without an entry.
      def tried? = !push.nil? && !pending? && !push.in_shop?
      # The entries of the shop a person may say the franchise is.
      def candidates = spelled + similar
      # What the row's button carries of the similar entries it named: the
      # request holds only where the row still names the same ones.
      def seen = Digest::SHA256.hexdigest(similar.map { |found| found["id"] }.sort.join("\n")).first(32)
    end

    attr_reader :categories, :domain

    def initialize(references: Shopify::References.latest)
      @references = references
      @categories = references.categories
      @domain = FeedSettings.shopify_shop_domain
    end

    # Whether the shop's references were read at all: without a reading
    # nothing is known of the shop's entries or its categories.
    def read? = !@references.empty?

    # When the shop's entries were last read (nil: never).
    def read_at = @references.read_at

    # The kind of entry the shop's franchises are (nil: not read).
    def franchise_type = @references.franchise_type

    # Why the page creates no entry now, as a sentence; nil where it does.
    # The switch is the owner's, as for every push from the admin interface.
    def not_creating
      return "the owner's switch for writing to the shop from these pages is off (Settings, SHOPIFY_ADMIN_PUSH_ENABLED)" unless FeedSettings.shopify_admin_push_enabled?

      "the app is not connected to a shop" unless FeedSettings.shopify_configured?
    end

    def creates? = not_creating.nil?

    # Main or side (#121): how many franchises nobody sorted yet that the
    # table's form can save, how many get their sorting with "Confirm",
    # and whether a franchise is main.
    # The dashboard and the daily report take this number too
    # (Admin::ShopNumbers#franchises_not_sorted): for it alone, only the
    # franchises nobody sorted are read, and no similar name is looked for,
    # which is the slow part of a row and plays no part in Row#to_sort?.
    def unsorted = to_sort.size

    # The first franchises behind that number, and the first a person has to
    # confirm, in the order of the page: the names beside the two reasons on
    # the dashboard (Admin::AttentionNames).
    def first_unsorted(count) = to_sort.sort_by { |row| [ place(row), row.franchise.name.downcase ] }.first(count).map(&:franchise)
    def first_proposed(count) = Franchise.proposed.sort_by { |franchise| franchise.name.downcase }.first(count)

    def sorted_with_confirm = rows.count { |row| row.confirms? && !row.sorted? }
    def any_main? = rows.any? { |row| row.franchise.standing == Imports::Standing::MAIN }
    def pending? = rows.any?(&:pending?)

    # Proposed franchises first: they hold their products back. Then the
    # confirmed ones the shop has no entry for, which stop every push of
    # their products. Then those nobody sorted into main or side (#121),
    # which count as side until somebody does.
    def rows = @rows ||= built(Franchise.all).sort_by { |row| [ place(row), row.franchise.name.downcase ] }

    def find(franchise) = rows.detect { |found| found.franchise.id == franchise.id }

    private

    def to_sort = @to_sort ||= (@rows || built(Franchise.where(standing: nil), similar: false)).select(&:to_sort?)

    # A row for each franchise of the scope, in no order. similar: false
    # leaves the similar names out, for a count that does not need them.
    def built(scope, similar: true)
      franchises = scope.includes(:aliases, :characters).to_a
      products = PreparedProduct.where(franchise_id: franchises.map(&:id)).group(:franchise_id).count
      pushes = FranchisePush.latest_by_franchise(franchises.map(&:id))
      franchises.map { |franchise| row(franchise, products[franchise.id].to_i, pushes[franchise.id], similar: similar) }
    end

    def row(franchise, products, push, similar:)
      entry = @references.franchise_entry(franchise)
      linked = franchise.shopify_metaobject_id.present?
      in_shop = linked || entry.present?
      spelled = in_shop ? [] : spelled_as(franchise)
      similar = in_shop || !similar ? [] : similar_to(franchise, push).reject { |found| spelled.any? { |known| known["id"] == found["id"] } }
      Row.new(franchise: franchise, products: products, entry: entry, shop_category: entry&.data&.dig("category").presence,
              spelled: spelled, similar: similar, gone: linked && entry.nil? && read?, push: push, shop_products: shop_products(entry))
    end

    # A franchise linked to an entry the shop no longer shows is one to
    # settle, like one without an entry.
    def place(row)
      return 0 if row.franchise.proposed?
      return 1 unless row.in_shop? && !row.gone

      row.sorted? ? 3 : 2
    end

    # What the latest reading counted of the shop's products of a franchise:
    # the tally of their categories, summed (Shopify::References), so a
    # product without a category is not in it.
    def shop_products(entry) = entry && entry.data["categories"].to_h.values.sum(&:to_i)

    # The shop's entries under the official name or a spelling of the
    # franchise, where none has its name: the creation would link such an
    # entry (Franchises::ShopEntry), so the row offers the link, not a
    # creation.
    def spelled_as(franchise)
      keys = ([ Imports::Names.title_key(franchise.official_name) ] + franchise.aliases.map(&:name_key)).compact_blank.uniq
      keys.flat_map { |key| entries_by_key.fetch(key, []) }.uniq.map { |entry| named(entry) }
    end

    # The shop's entries with a similar name: those of the latest reading,
    # and those the latest attempt's own reading found, which the stored
    # reading may lack. Naming them is what lets the next attempt pass.
    # Only an entry with an ID of the shop's is named: a person may say the
    # franchise is that entry, and the link is its ID.
    def similar_to(franchise, push)
      names = [ franchise.name, franchise.official_name ].compact.map { |name| Franchises::Similarity.read(name) }
      stored = read_entries.select { |_entry, read| names.any? { |name| Franchises::Similarity.similar?(name, read) } }.map { |entry, _read| named(entry) }
      (stored + Array(push&.similar_entries).grep(Hash).map { |entry| entry.slice("id", "name", "handle") })
        .select { |entry| entry["id"].to_s.match?(Franchises::ShopEntry::ID) && entry["name"].present? }.uniq { |entry| entry["id"] }
    end

    def named(entry) = { "id" => entry.shop_id, "name" => entry.name, "handle" => entry.handle }

    def shop_entries = @shop_entries ||= @references.entries(@references.franchise_type)
    def entries_by_key = @entries_by_key ||= shop_entries.group_by(&:name_key)
    # Each entry with its name as the similarity rule reads it, read once
    # for all franchises of the page.
    def read_entries = @read_entries ||= shop_entries.map { |entry| [ entry, Franchises::Similarity.read(entry.name) ] }
  end
end
