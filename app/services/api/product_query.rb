module Api
  # Product listings and lookups shared by the REST API and the MCP endpoint,
  # so that both read the catalogue through the same rules. Read-only.
  #
  # A product is "published" once its details have been extracted. Products
  # that are still pending or whose first extraction failed have no
  # published_at; a listing that asks for them is ordered by discovery time.
  class ProductQuery
    UNPUBLISHED_STATUSES = %w[pending failed].freeze
    CHANGES_PER_PRODUCT = 25
    DETAIL_INCLUDES = [ :supplier, { images: :variant_images, variants: :variant_images } ].freeze
    REFERENCE = /\A([a-z0-9_-]+):(.+)\z/i

    def initialize(supplier: nil, statuses: nil, availabilities: nil, studio: nil, franchise: nil, search: nil, since: nil, updated_since: nil)
      @supplier = supplier
      @statuses = statuses
      @availabilities = availabilities
      @studio = studio
      @franchise = franchise
      @search = search
      @since = since
      @updated_since = updated_since
    end

    def listing_order_column
      @statuses.present? && @statuses.intersect?(UNPUBLISHED_STATUSES) ? "first_seen_at" : "published_at"
    end

    def scope
      scope = Product.all
      scope = scope.where(supplier: @supplier) if @supplier
      scope = scope.where(extraction_status: @statuses) if @statuses.present?
      scope = scope.where(availability: @availabilities) if @availabilities.present?
      scope = scope.where("lower(products.studio) = ?", @studio.to_s.strip.downcase) if @studio.present?
      scope = scope.where("lower(products.franchise) = ?", @franchise.to_s.strip.downcase) if @franchise.present?
      scope = scope.search(@search) if @search.present?
      # `since` means "published since" (for listings without details yet,
      # "first seen since"). A listing that was old at first sight is
      # published with the date of its first picture, so `since` does not
      # deliver it as new.
      scope = scope.where(listing_order_column => @since..) if @since
      # Meaningful content changes only; a re-scrape that finds nothing new does not count.
      scope = scope.where(content_changed_at: @updated_since..) if @updated_since
      scope
    end

    def self.with_details(scope)
      scope.includes(*DETAIL_INCLUDES)
    end

    # Accepts the numeric id or "<supplier>:<external_id>", e.g. "fnc:21577".
    def self.find(reference)
      scope = with_details(Product.all)
      id = reference.to_s
      if (match = id.match(REFERENCE))
        scope.for_supplier_slug(match[1].downcase).find_by!(external_id: match[2])
      else
        raise ActiveRecord::RecordNotFound unless id.match?(/\A\d+\z/)

        scope.find(id)
      end
    end

    # The newest recorded changes of each product since a point in time.
    def self.changes_since(products, since, per_product: CHANGES_PER_PRODUCT)
      ProductChange.where(product_id: products.map(&:id), detected_at: since..).order(detected_at: :desc, id: :desc)
                   .group_by(&:product_id).transform_values { |changes| changes.first(per_product) }
    end
  end
end
