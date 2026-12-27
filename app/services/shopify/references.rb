module Shopify
  # What a product in the shop refers to: the location its stock lies in,
  # the sales channels, the languages, the shop's own metafield definitions
  # and the entries they point to (franchise, studio, scale, edition, colour,
  # warehouse location), and the selling plan groups. With them, Shopify's
  # standard product category the owner chose for a new product
  # (ProductPlan::STANDARD_CATEGORY), which is Shopify's and not the shop's.
  #
  #   Shopify::References.refresh!             # reads the shop, replaces the rows
  #   references = Shopify::References.latest  # what was read last
  #   references.entry("scale", "1:6")
  #
  # Nothing of this is a constant in the code. Which entries a metafield
  # takes is read from its definition; an ID is used only as it was read,
  # and a reading has an age (read_at) the caller can refuse.
  #
  # Reading needs queries only. A reading that fails in any part replaces
  # nothing: the rows are always one complete reading.
  class References
    # The shop's own product metafields live in this namespace.
    NAMESPACE = "hsmc_meta".freeze
    PAGE = 250
    PAGE_LIMIT = 40
    # Products are read in smaller pages (two metafields each), and there
    # are many more of them than of anything else.
    PRODUCT_PAGE = 100
    PRODUCT_PAGE_LIMIT = 500
    ALL_APPS = "app_id:ALL".freeze
    # The kind of the row that records the search for the standard category.
    TAXONOMY_CATEGORY = "taxonomy_category".freeze
    # How Shopify writes the path of a category in its full name.
    CATEGORY_PATH = " > ".freeze
    # The mark of a row the import added between two readings (add_entry):
    # true where it created the entry in the shop.
    ADDED = "created_by_import".freeze

    Reading = Data.define(:read_at, :counts)

    # What tells one content of the table from another: PostgreSQL's own
    # address (ctid) and writing transaction (xmin) of every row a session
    # sees. Every write to a row changes them, whoever made it and however;
    # updated_at does not (update_all leaves it alone).
    VERSION = [ "COUNT(*)", "SUM(hashtextextended(ctid::text || ':' || xmin::text, 0))" ].map { |sql| Arel.sql(sql).freeze }.freeze

    QUERIES = {
      locations: <<~GRAPHQL,
        query ReferenceLocations {
          locations(first: 50, includeInactive: true) { nodes { id name isActive fulfillsOnlineOrders isFulfillmentService } }
        }
      GRAPHQL
      publications: <<~GRAPHQL,
        query ReferencePublications { publications(first: 50) { nodes { id catalog { title } } } }
      GRAPHQL
      locales: <<~GRAPHQL,
        query ReferenceLocales { shopLocales { locale name primary published } }
      GRAPHQL
      metafield_definitions: <<~GRAPHQL,
        query ReferenceMetafieldDefinitions($first: Int!, $after: String) {
          metafieldDefinitions(ownerType: PRODUCT, first: $first, after: $after) {
            nodes { id name namespace key type { name } validations { name value } }
            pageInfo { hasNextPage endCursor }
          }
        }
      GRAPHQL
      metaobject_definitions: <<~GRAPHQL,
        query ReferenceMetaobjectDefinitions($first: Int!, $after: String) {
          metaobjectDefinitions(first: $first, after: $after) {
            nodes { id type name }
            pageInfo { hasNextPage endCursor }
          }
        }
      GRAPHQL
      metaobjects: <<~GRAPHQL,
        query ReferenceMetaobjects($type: String!, $first: Int!, $after: String) {
          metaobjects(type: $type, first: $first, after: $after) {
            nodes { id handle displayName }
            pageInfo { hasNextPage endCursor }
          }
        }
      GRAPHQL
      # Which category the shop's own products of a franchise carry.
      product_conventions: <<~GRAPHQL,
        query ReferenceProductConventions($first: Int!, $after: String) {
          products(first: $first, after: $after) {
            nodes {
              franchise: metafield(namespace: "#{NAMESPACE}", key: "franchise") { value }
              category: metafield(namespace: "#{NAMESPACE}", key: "category") { value }
            }
            pageInfo { hasNextPage endCursor }
          }
        }
      GRAPHQL
      selling_plan_groups: <<~GRAPHQL,
        query ReferenceSellingPlanGroups($query: String) {
          sellingPlanGroups(first: 50, query: $query) { nodes { id name merchantCode appId } }
        }
      GRAPHQL
      # Shopify's product taxonomy, searched by a category's name (API
      # version 2026-10: QueryRoot.taxonomy, Taxonomy.categories). It needs
      # no access scope.
      standard_category: <<~GRAPHQL
        query ReferenceStandardCategory($search: String!, $first: Int!, $after: String) {
          taxonomy {
            categories(search: $search, first: $first, after: $after) {
              nodes { id fullName }
              pageInfo { hasNextPage endCursor }
            }
          }
        }
      GRAPHQL
    }.freeze

    class << self
      # The latest stored reading. The rows are loaded once per process and
      # kept with the version of the table they were loaded at; every use
      # asks for the version, by one small statement, and loads them again
      # where it differs (#151). So a use never gets less than a load of its
      # own would give it: a write of this process or another one is seen by
      # the next use, one a transaction has not committed only by the
      # session that made it, and one that was rolled back by nobody.
      #
      # All threads share what is kept, so it is frozen. The version is read
      # before the rows, and neither comes from the query cache of a request
      # or a job: a write in between makes the next use load again, and rows
      # older than their version are never kept. Two threads that load at
      # the same time load twice, and each keeps its own pair.
      def latest
        ShopReference.uncached do
          version = ShopReference.pick(*VERSION)
          kept_at, kept = @latest
          return kept if kept && kept_at == version

          new.freeze.tap { |loaded| @latest = [ version, loaded ].freeze }
        end
      end

      # Reads the shop and replaces what was stored. Returns a Reading.
      # An entry the import added while the shop was being read (created
      # there, or found by a creation's own reading: add_entry) is kept:
      # this reading began before the entry was there, and removing its row
      # would make the next plan miss an entry the shop has. The reading
      # after it brings the entry or removes the row.
      def refresh!(client: Client.new, now: Time.current)
        began = Time.current
        rows = Reader.new(client).rows
        ShopReference.transaction do
          gone = ShopReference.where.not(shop_id: rows.map { |row| row[:shop_id] })
          gone.where.not("jsonb_exists(data, :added) AND read_at >= :began", added: ADDED, began: began).delete_all
          rows.each do |row|
            record = ShopReference.find_or_initialize_by(shop_id: row[:shop_id])
            record.update!(row.merge(read_at: now))
          end
        end
        EventLog.info("shopify.references", rows: rows.size)
        Reading.new(read_at: now, counts: rows.map { |row| row[:reference_type] ? "#{row[:kind]}: #{row[:reference_type]}" : row[:kind] }.tally)
      end

      def key(name) = Imports::Names.title_key(name)

      # When the shop's own references were read (nil: never), from the
      # database alone. The row of the standard category is no reference of
      # the shop's: a reading that found nothing of the shop is none.
      def read_at = ShopReference.where.not(kind: TAXONOMY_CATEGORY).minimum(:read_at)

      # Whether the stored reading looked for the standard category the code
      # names, found or not. A reading stored before it did has no such row.
      def standard_category_searched? = ShopReference.exists?(kind: TAXONOMY_CATEGORY, name: ProductPlan::STANDARD_CATEGORY)

      # An entry the import has just created in the shop, or (created:
      # false) found there by a reading of its own. The next reading brings
      # it anyway; until then a plan has to know it.
      def add_entry(type:, shop_id:, handle:, name:, created: true, now: Time.current)
        ShopReference.create!(kind: "entry", reference_type: type, shop_id: shop_id, handle: handle, name: name, name_key: key(name), data: { ADDED => created }, read_at: now)
      end

      # An entry a reading of its own found in the shop (StudioCheck): added
      # where the stored reading lacks it, and called what the shop calls it
      # now where it was renamed since.
      def keep_entry(type:, shop_id:, handle:, name:, now: Time.current)
        row = ShopReference.find_by(shop_id: shop_id) or return add_entry(type: type, shop_id: shop_id, handle: handle, name: name, created: false, now: now)
        row.update!(handle: handle, name: name, name_key: key(name))
      rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid
        # A reading in another process may have stored it in between: then it is known, which is all that was wanted.
        raise unless ShopReference.exists?(shop_id: shop_id)
      end
    end

    # rows: a reading of one's own; without them the stored rows, loaded for
    # this object alone. The application asks for .latest.
    def initialize(rows = ShopReference.order(:id).to_a)
      @rows = rows
    end

    # For a reading several callers share: nobody can change the rows, their
    # values or the lists they are handed, and what is grouped on demand is
    # grouped now.
    def freeze
      @rows.each do |row|
        row.readonly!
        row.freeze
        row.attributes.each_value { |value| deep_freeze(value) }
      end
      [ @rows, by_kind, entries_by_type, entries_by_key, studio_names ].each { |grouped| deep_freeze(grouped) }
      super
    end

    # Whether nothing of the shop is stored, and since when what is.
    def empty? = shop_rows.empty?
    def read_at = shop_rows.map(&:read_at).min

    # The row that records the search for the standard category the code
    # names (ProductPlan::STANDARD_CATEGORY), found or not; nil where the
    # references were read before the search existed.
    def standard_category_search = of(TAXONOMY_CATEGORY).detect { |row| row.name == ProductPlan::STANDARD_CATEGORY }

    # The category itself: only where exactly one of Shopify's categories
    # has the full name. Its ID is the row's shop_id.
    def standard_category = standard_category_search&.then { |row| row if row.data["found"] == 1 }

    def locations = of("location")
    def publications = of("publication")
    def selling_plan_groups = of("selling_plan_group")

    # Where new stock is entered. Only an unambiguous answer is one: with
    # several active locations of the shop's own, a person has to say which.
    def stock_location
      own = locations.select { |row| row.data["active"] && !row.data["fulfillment_service"] }
      own.first if own.one?
    end

    def primary_locale = of("locale").detect { |row| row.data["primary"] }&.handle

    # The published languages a product is translated into: [ "de", "fr" ].
    # Every language but the main one, published or not.
    def other_locales = of("locale").reject { |row| row.data["primary"] }.map(&:handle)
    def translation_locales
      of("locale").select { |row| row.data["published"] && !row.data["primary"] }.map(&:handle)
    end

    # The definition of one of the shop's own product metafields: "scale".
    def definition(key) = of("metafield_definition").detect { |row| row.handle == "#{NAMESPACE}.#{key}" }

    def entries(type) = entries_by_type.fetch(type, [])

    # Whether a type has an entry with this key (References.key).
    def key?(type, key) = keys_of(type).key?(key)

    # The entry of a type with this name, however it is spaced or
    # punctuated. Of two entries with one name, the one whose handle is the
    # plain name is meant: the shop has "Purple" twice.
    def entry(type, name)
      key = self.class.key(name)
      return nil if key.blank?

      found = keys_of(type).fetch(key, [])
      found.detect { |row| row.handle == Imports::Names.slug(name) } || found.first
    end

    def entry_by_handle(type, handle) = entries(type).detect { |row| row.handle == handle.to_s }

    # The kind of entry the shop's franchises are, as the definition of its
    # metafield names it.
    def franchise_type = definition("franchise")&.data&.dig("points_to")

    # The kind of entry the shop's studios are, as the definition of its metafield names it.
    def studio_type = definition("manufacturer")&.data&.dig("points_to")

    # The shop's studios that may be this one under another spelling:
    # [ [ entry, what is alike ], … ] (StudioNames). A studio the shop has
    # by this name is .entry's to find.
    def studios_alike(name)
      mine = StudioNames.read(name)
      studio_names.filter_map { |row, read| StudioNames.alike(mine, read)&.then { |why| [ row, why ] } }
    end

    # The shop's entry of a franchise of the directory: the one it is
    # linked to, else the one of its name.
    def franchise_entry(franchise)
      type = franchise_type or return nil
      linked = entry_by_id(franchise.shopify_metaobject_id) if franchise.shopify_metaobject_id.present?
      linked&.reference_type == type ? linked : entry(type, franchise.name)
    end

    # The categories the shop files a franchise under (#115): the choices of
    # its metafield's definition; where the definition names none, the
    # categories the shop's own products carry. Never a list of the code's.
    def categories
      choices = Array(definition("category")&.data&.dig("choices")).map(&:to_s)
      choices.presence || entries(franchise_type).flat_map { |row| row.data["categories"].to_h.keys }.uniq.sort
    end
    def entry_by_id(shop_id) = @rows.detect { |row| row.entry? && row.shop_id == shop_id.to_s }
    def selling_plan_group(name) = selling_plan_groups.detect { |row| row.name_key == self.class.key(name) }

    private

    # Grouped once per instance, whose rows never change: a page that looks
    # up thousands of words (Admin::OptionWords) must not scan every row for each.
    def entries_by_type = @entries_by_type ||= @rows.select(&:entry?).group_by(&:reference_type)
    def entries_by_key = @entries_by_key ||= entries_by_type.transform_values { |rows| rows.group_by(&:name_key) }
    def keys_of(type) = entries_by_key.fetch(type, {})
    # Every studio with its name as it is compared, read once: a run and the lists ask for many products.
    def studio_names = @studio_names ||= entries(studio_type).map { |row| [ row, StudioNames.read(row.name) ] }
    def by_kind = @by_kind ||= @rows.group_by(&:kind)

    def deep_freeze(value)
      case value
      when Hash then value.each { |key, held| [ key, held ].each { |part| deep_freeze(part) } }.freeze
      when Array then value.each { |held| deep_freeze(held) }.freeze
      when String then value.freeze
      end
    end

    def of(kind) = by_kind.fetch(kind, [])
    def shop_rows = @rows.reject { |row| row.kind == TAXONOMY_CATEGORY }

    # Turns the shop's answers into rows.
    class Reader
      def initialize(client)
        @client = client
      end

      def rows
        definitions = metafield_definitions
        types = metaobject_types
        wanted = definitions.filter_map { |definition| types[definition[:data]["points_to_id"]] }.uniq
        definitions.each do |definition|
          type = types[definition[:data].delete("points_to_id")]
          definition[:data]["points_to"] = type if type
        end

        rows = wanted.flat_map { |type| entries(type) }
        franchise_type = definitions.detect { |definition| definition[:handle] == "#{NAMESPACE}.franchise" }&.dig(:data, "points_to")
        add_conventions(rows.select { |row| row[:reference_type] == franchise_type }) if franchise_type && definitions.any? { |definition| definition[:handle] == "#{NAMESPACE}.category" }

        locations + publications + locales + definitions + rows + selling_plan_groups + [ standard_category ]
      end

      private

      def locations
        nodes(:locations, "locations").map do |node|
          row("location", node["id"], node["name"], data: {
            "active" => node["isActive"] == true, "fulfills_online_orders" => node["fulfillsOnlineOrders"] == true,
            "fulfillment_service" => node["isFulfillmentService"] == true
          })
        end
      end

      # The catalog of a channel is called "Channel Catalog 123 for Online
      # Store"; the channel's own name is what a person knows.
      def publications
        nodes(:publications, "publications").map do |node|
          title = node.dig("catalog", "title").to_s
          row("publication", node["id"], title.sub(/\AChannel Catalog \d+ for /, "").presence || node["id"], data: { "catalog_title" => title })
        end
      end

      def locales
        Array(@client.query(QUERIES.fetch(:locales)).data["shopLocales"]).map do |locale|
          row("locale", "locale/#{locale['locale']}", locale["name"].presence || locale["locale"], handle: locale["locale"],
              data: { "primary" => locale["primary"] == true, "published" => locale["published"] == true })
        end
      end

      def metafield_definitions
        pages(:metafield_definitions, "metafieldDefinitions").filter_map do |node|
          next unless node["namespace"] == NAMESPACE

          validations = Array(node["validations"]).to_h { |validation| [ validation["name"], validation["value"] ] }
          row("metafield_definition", node["id"], node["name"], handle: "#{node['namespace']}.#{node['key']}", data: {
            "type" => node.dig("type", "name"), "points_to_id" => validations["metaobject_definition_id"], "choices" => choices(validations["choices"])
          }.compact)
        end
      end

      # Definition ID => type: "gid://shopify/MetaobjectDefinition/1" => "franchise".
      def metaobject_types
        pages(:metaobject_definitions, "metaobjectDefinitions").to_h { |node| [ node["id"], node["type"] ] }
      end

      def entries(type)
        pages(:metaobjects, "metaobjects", { "type" => type }).map do |node|
          row("entry", node["id"], node["displayName"].presence || node["handle"], handle: node["handle"], reference_type: type)
        end
      end

      # Shopify lets an app change only the groups it created itself: which
      # ones those are is part of the reading.
      # What the shop's products of a franchise are filed under. A franchise
      # gets a category only when more than half of its products agree.
      def add_conventions(franchises)
        tallies = Hash.new { |hash, key| hash[key] = Hash.new(0) }
        pages(:product_conventions, "products", {}, size: PRODUCT_PAGE, limit: PRODUCT_PAGE_LIMIT).each do |node|
          franchise = node.dig("franchise", "value").presence
          category = node.dig("category", "value").to_s.squish.presence
          tallies[franchise][category] += 1 if franchise && category
        end
        franchises.each do |row|
          tally = tallies[row[:shop_id]]
          next if tally.empty?

          category, count = tally.max_by { |_name, number| number }
          row[:data] = row[:data].merge("categories" => tally, "category" => (category if count * 2 > tally.values.sum)).compact
        end
      end

      def selling_plan_groups
        own = nodes(:selling_plan_groups, "sellingPlanGroups", "query" => nil).map { |node| node["id"] }
        nodes(:selling_plan_groups, "sellingPlanGroups", "query" => ALL_APPS).map do |node|
          row("selling_plan_group", node["id"], node["name"], data: { "app" => node["appId"], "merchant_code" => node["merchantCode"], "own" => own.include?(node["id"]) })
        end
      end

      # Shopify's standard category of a new product, searched by its own
      # name. Only a category whose full name is exactly the owner's counts:
      # not a child of it, not another with the word in its name, not the
      # same words written otherwise. One row records the search either way:
      # with the category's ID where exactly one was found, without one where
      # none or several were. So a reading that found nothing is told apart
      # from one made before the search existed (ReferenceReading.due?), and
      # the plan says which (ProductPlan#standard_category).
      def standard_category
        wanted = ProductPlan::STANDARD_CATEGORY
        search = wanted.split(CATEGORY_PATH).last
        ids = pages(:standard_category, %w[taxonomy categories], { "search" => search }).select { |node| node["fullName"] == wanted }.map { |node| node["id"] }.uniq
        data = { "search" => search, "found" => ids.size }
        return row(TAXONOMY_CATEGORY, ids.sole, wanted, data: data) if ids.one?

        row(TAXONOMY_CATEGORY, "#{TAXONOMY_CATEGORY}/#{wanted}", wanted, data: data.merge("ids" => ids))
      end

      def row(kind, shop_id, name, handle: nil, reference_type: nil, data: {})
        { kind: kind, reference_type: reference_type, shop_id: shop_id, handle: handle, name: name.to_s.squish, name_key: References.key(name).presence || shop_id, data: data }
      end

      def choices(value)
        list = JSON.parse(value.to_s)
        list if list.is_a?(Array)
      rescue JSON::ParserError
        nil
      end

      def nodes(query, field, variables = {})
        Array(@client.query(QUERIES.fetch(query), variables).data.dig(field, "nodes"))
      end

      # Every page of a list. A list that does not end is an error, not a
      # truncated reading: half a list of studios would create duplicates.
      # field: the list's name in the answer, or its path (["taxonomy", "categories"]).
      def pages(query, field, variables = {}, size: PAGE, limit: PAGE_LIMIT)
        path = Array(field)
        found = []
        cursor = nil
        limit.times do
          data = @client.query(QUERIES.fetch(query), variables.merge("first" => size, "after" => cursor)).data
          connection = path.reduce(data) { |node, key| node.fetch(key) }
          found.concat(Array(connection["nodes"]))
          return found unless connection.dig("pageInfo", "hasNextPage")

          cursor = connection.dig("pageInfo", "endCursor")
        end
        raise Error, "The shop's list #{path.join('.')} did not end after #{limit} pages."
      end
    end
  end
end
