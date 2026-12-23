# Supplier adapters and the value objects they exchange with the
# synchronisation layer. Nothing in here touches the database.
module Suppliers
  class Error < StandardError; end
  # The page does not have the structure the adapter expects.
  class ParseError < Error; end
  # A catalog page parsed correctly but lists no products.
  class EmptyCatalogError < ParseError; end
  class NotAProductPageError < ParseError; end
  class UnsupportedUrlError < Error; end
  class UnknownAdapterError < Error; end

  # severity: "info" (FYI), "review" (a human should look), "error" (critical data missing)
  Warning = Data.define(:code, :message, :field, :severity) do
    def self.build(code, message, field: nil, severity: "review")
      new(code: code.to_s, message: message.to_s, field: field&.to_s, severity: severity.to_s)
    end

    def to_h = { "code" => code, "message" => message, "field" => field, "severity" => severity }.compact
  end

  CatalogEntry = Data.define(:external_id, :title, :url, :thumbnail_url, :position, :raw) do
    def identity = external_id.presence || url
  end

  # What a catalog page says about its own place: "Showing 21 to 40 of 5767".
  CatalogCount = Data.define(:first, :last, :total) do
    # Whether the page says it shows the catalog's last listing.
    def end? = last == total
  end

  # stated: the page's CatalogCount, or nil where it states none.
  # unlinked: the cards that have an ID but no link to a listing's address,
  # as entries without a url. They are no entries: the synchronisation reads
  # a listing by its address. The catalogue walk keeps them by their ID.
  # unread: how many cards of the page gave neither an entry nor an ID.
  CatalogPage = Data.define(:url, :page_number, :entries, :next_page_url, :sort, :stated, :unlinked, :unread) do
    def initialize(stated: nil, unlinked: [], unread: 0, **rest) = super

    # Every card the page showed.
    def cards = entries.size + unlinked.size + unread
  end

  # Everything fetched for one product: the page body plus auxiliary responses
  # (storefront price lookups, image checks). Parsing a source is deterministic.
  ProductSource = Data.define(:url, :status, :body, :auxiliary, :fetched_at) do
    def initialize(url:, body:, status: 200, auxiliary: {}, fetched_at: nil)
      super(url: url, status: status, body: body, auxiliary: auxiliary || {}, fetched_at: fetched_at)
    end
  end

  VariantData = Struct.new(
    :key, :external_id, :name, :options, :scale, :full_price, :deposit_price, :remaining_balance,
    :installment_plan, :currency, :price_source, :dimensions, :packaging_dimensions, :availability,
    :stock_quantity, :position, :image_keys, :raw,
    keyword_init: true
  ) do
    def initialize(**attributes)
      super
      self.options ||= {}
      self.installment_plan ||= []
      self.image_keys ||= []
      self.raw ||= {}
      self.position ||= 0
    end
  end

  ImageData = Struct.new(
    :key, :external_id, :original_url, :source_url, :zoom_url, :thumbnail_url, :position, :primary,
    :alt_text, :width, :height, :content_type, :byte_size, :content_hash, :url_origin,
    :verification_status, :verified_at, :variant_keys,
    keyword_init: true
  ) do
    def initialize(**attributes)
      super
      self.variant_keys ||= []
      self.url_origin ||= "page"
      self.verification_status ||= "unverified"
      self.primary = false if primary.nil?
    end
  end

  ProductData = Struct.new(
    :external_id, :canonical_url, :title, :studio, :character, :franchise, :product_type, :scale,
    :material, :description, :features, :edition_size, :availability, :release_date,
    :release_date_raw, :release_date_precision, :dimensions, :packaging_dimensions, :currency,
    :stock_quantity, :variants, :images, :source_values, :raw, :warnings,
    keyword_init: true
  ) do
    def initialize(**attributes)
      super
      self.features ||= []
      self.variants ||= []
      self.images ||= []
      self.source_values ||= {}
      self.raw ||= {}
      self.warnings ||= []
      self.availability ||= "unknown"
    end

    def warn(code, message, field: nil, severity: "review")
      warnings << Warning.build(code, message, field: field, severity: severity)
    end
  end
end
