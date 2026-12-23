module Synchronization
  # Resolves which Product row a supplier product belongs to.
  #
  # Identity is the supplier's own product ID wherever one exists; the canonical
  # URL is the fallback. A product first known only by URL (for example a manual
  # import) adopts its ID as soon as one is seen, instead of becoming a duplicate.
  # A product whose URL slug changes keeps its row because the ID still matches.
  class ProductIdentity
    def initialize(supplier)
      @supplier = supplier
    end

    def locate(external_id:, url:)
      by_id = external_id.present? ? @supplier.products.find_by(external_id: external_id.to_s) : nil
      by_url = url.present? ? @supplier.products.find_by(source_url: url) : nil
      [ by_id, by_url ]
    end

    # Returns [product, created]. `attributes` are applied only on creation.
    def find_or_create(external_id:, url:, attributes: {})
      attempts = 0
      begin
        by_id, by_url = locate(external_id: external_id, url: url)
        product = by_id || by_url
        return [ adopt(product, by_url, external_id: external_id, url: url), false ] if product

        # Savepoint: a uniqueness violation must not poison an enclosing transaction.
        created = Product.transaction(requires_new: true) do
          @supplier.products.create!({ external_id: external_id.presence, source_url: url }.merge(attributes))
        end
        [ created, true ]
      rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid => e
        # Another process registered the same product between our lookup and
        # our insert. Depending on timing that surfaces as a database
        # constraint violation or as the model's uniqueness validation.
        raise if e.is_a?(ActiveRecord::RecordInvalid) && !taken?(e.record)

        attempts += 1
        retry if attempts < 3
        raise
      end
    end

    # Brings an existing row in line with the identity just observed.
    def adopt(product, by_url, external_id:, url:)
      if by_url && by_url != product
        resolve_url_conflict(keep: product, other: by_url, url: url)
        by_url = nil
      end

      updates = {}
      updates[:external_id] = external_id.to_s if product.external_id.blank? && external_id.present?
      if url.present? && product.source_url != url && (by_url.nil? || by_url == product)
        updates[:source_url] = url
        updates[:raw_data] = product.raw_data.merge("previous_source_urls" => (Array(product.raw_data["previous_source_urls"]) + [ product.source_url ]).uniq.last(10))
      end
      product.update!(updates) if updates.any?
      product
    end

    private

    def taken?(record)
      record.errors.details.values.flatten.any? { |detail| detail[:error] == :taken }
    end

    # Two rows claim the same product: one found by ID, one by URL.
    def resolve_url_conflict(keep:, other:, url:)
      if other.external_id.blank?
        # `other` is a URL-only stub of the same product: fold it into the row that has the ID.
        keep.update_columns(first_seen_at: [ keep.first_seen_at, other.first_seen_at ].min)
        FirstPicture.note(keep, other.first_picture_at)
        other.destroy!
        EventLog.info("identity.merged", supplier: @supplier.slug, kept: keep.id, removed: other.id)
      else
        # The supplier reassigned the URL to a different product ID.
        other.update!(
          source_url: "#{url}#superseded-#{other.id}",
          needs_review: true,
          extraction_warnings: other.warnings + [ Suppliers::Warning.build("source_url_reassigned", "The supplier now serves product #{keep.external_id} at this product's former URL.", field: "source_url").to_h ]
        )
        EventLog.warn("identity.url_reassigned", supplier: @supplier.slug, product: other.id, now: keep.id)
      end
    end
  end
end
