module Shopify
  # Which products of the import the shop may have twice
  # (bin/rails shopify:duplicates, #104): what the rule for a similar
  # product finds for the products that are linked, and for the ready ones
  # that are not. It reads the shop's products once and asks for no SKU; it
  # writes nothing and decides nothing. A person looks at each pair.
  #
  #   report = Shopify::DuplicateReport.new(client: Shopify::Client.new)
  #   puts Shopify::DuplicateReport.text(report.call)
  #
  # What the shop has twice among products the import does not know is not
  # in it (#51).
  class DuplicateReport
    # prepared, and match: the product of the shop that is like it, other
    # than its own. status: what the shop has its own product as, nil for one
    # without a link and for one the shop no longer has. said: the row of
    # other_statues, where a person said that match is another statue.
    Row = Data.define(:prepared, :match, :status, :said) do
      def link = prepared.shop_product
      # Whether only the rule of #104 finds it.
      def new? = match.wider?
      def list
        return "unlinked" if link.nil?

        link.created? ? "created" : "existing"
      end
    end

    Result = Data.define(:looked_at, :rows) do
      def in_list(name) = rows.select { |row| row.list == name }
    end

    LISTS = {
      "created" => "Created by the import, and the shop has another product like it",
      "existing" => "Linked to a product the shop had, and the shop has another product like it",
      "unlinked" => "Without a link, and the shop has a product like it: its creation stops unless a person said that one is another statue"
    }.freeze

    # The products it looks at unless it is told which: linked, or ready.
    def self.scope
      PreparedProduct.where(id: ShopProduct.select(:prepared_product_id)).or(PreparedProduct.in_state("ready"))
    end

    def initialize(client: Client.new, references: References.latest)
      @catalogue = Catalogue.new(client: client)
      @existing = ExistingProducts.new(client: client, catalogue: @catalogue)
      @references = references
    end

    # Raises Shopify::Error where the shop could not be read completely.
    def call(products = self.class.scope)
      products = products.includes(:franchise, :variants, :shop_product, :other_statues, :supplier_products, images: :product_image).order(:id).to_a
      statuses = @catalogue.products.to_h { |product| [ product.id, product.status ] }
      Result.new(looked_at: products.size, rows: products.flat_map { |prepared| rows(prepared, statuses) })
    end

    def self.text(result)
      lines = LISTS.flat_map do |name, heading|
        rows = result.in_list(name)
        [ "#{heading} (#{rows.size}):", *(rows.any? ? rows.map { |row| row_text(row) } : [ "  none" ]), "" ]
      end
      sums = LISTS.keys.map { |name| "#{result.in_list(name).size} #{name}" }.join(", ")
      lines << "#{result.looked_at} prepared #{'product'.pluralize(result.looked_at)} looked at. Pairs: #{sums}; of these #{result.rows.count(&:new?)} new " \
               "(only the rule of #104 finds them) and #{result.rows.count(&:said)} said to be another statue."
      lines << "Nothing was written."
      lines.join("\n")
    end

    def self.row_text(row)
      prepared = row.prepared
      supplier = " (supplier product #{prepared.supplier_product.id})" if prepared.supplier_product
      match = row.match
      [
        "  Prepared product #{prepared.id}#{supplier}, #{prepared.state}: #{prepared.title || '(no title)'}",
        ("    its product:  #{row.link.shopify_product_id} (#{row.status&.downcase || 'not in the shop any more'}), linked by #{row.link.linked_by} on #{FeedSettings.business_day(row.link.created_at).iso8601}" if row.link),
        "    #{(row.link ? 'another:' : 'in the shop:').ljust(13)} #{match.product_id} (#{match.status.downcase}) \"#{match.title}\"",
        "    #{row.new? ? 'new' : 'as before'}: #{"The same title. " if match.titled?}#{Likeness.sentence(match.agreed) if match.agreed}".rstrip,
        ("    #{row.said.decided_by} said it is another statue" if row.said)
      ].compact.join("\n")
    end
    private_class_method :row_text

    private

    # The vendor is the plan's, as where a push or a link asks: a plan reads
    # the database alone.
    def rows(prepared, statuses)
      own = prepared.shop_product&.shopify_product_id
      vendor = ProductPlan.call(prepared, references: @references).product&.dig("vendor")
      said = prepared.other_statues.index_by(&:shopify_product_id)
      @existing.matches(**ExistingProducts.asked(prepared, skus: [], vendor: vendor)).reject { |match| match.product_id == own }.map do |match|
        Row.new(prepared: prepared, match: match, status: statuses[own], said: said[match.product_id])
      end
    end
  end
end
