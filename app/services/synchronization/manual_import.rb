module Synchronization
  # Registers a single product by its supplier URL. The URL must be a product
  # URL of an explicitly supported, active supplier: nothing else is ever fetched.
  class ManualImport
    Result = Data.define(:product, :created, :supplier)

    def initialize(url)
      @url = url.to_s.strip
    end

    # Raises Suppliers::UnsupportedUrlError for anything that is not acceptable.
    def call
      raise Suppliers::UnsupportedUrlError, "Enter the URL of a supplier product page." if @url.empty?
      raise Suppliers::UnsupportedUrlError, "The URL is too long." if @url.length > 500

      supplier, canonical = Suppliers::Registry.resolve_product_url(@url)
      now = Time.current
      product, created = ProductIdentity.new(supplier).find_or_create(
        external_id: nil, url: canonical,
        attributes: { first_seen_at: now, last_seen_at: now, extraction_status: "pending", raw_data: { "manual_import" => { "requested_at" => now.utc.iso8601 } } }
      )
      product.update!(refetch_requested_at: now)
      EventLog.info("product.manual_import", supplier: supplier.slug, product: product.id, created: created)
      Result.new(product: product, created: created, supplier: supplier)
    end
  end
end
