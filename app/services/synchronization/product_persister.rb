module Synchronization
  # Writes parsed ProductData to the database in one transaction and records
  # what changed. Returns :created (details available for the first time),
  # :updated (meaningful content changed) or :unchanged.
  #
  # save! stores a reading of the supplier's page. reparse! stores the page
  # an earlier reading stored, parsed again (ProductSync#reparse): what the
  # parser says about it, with its changes, and nothing that says when or
  # how the supplier was last read. That page is as old as that reading,
  # and what happened at the supplier since (a failed reading, a listing
  # that is gone) is not undone by parsing it again.
  class ProductPersister
    Result = Data.define(:outcome, :changes, :product)

    def initialize(product, data, sync_run: nil, now: Time.current)
      @product = product
      @data = data
      @sync_run = sync_run
      @now = now
    end

    def save! = write(reading: true)

    def reparse! = write(reading: false)

    private

    def write(reading:)
      Product.transaction do
        @product.lock!
        keep_closing unless reading
        first_publication = !@product.published?
        before = ContentState.from_product(@product)
        after = ContentState.from_data(@data)
        changes = first_publication ? [] : ChangeDetector.new(before, after).changes

        assign_attributes(after, first_publication: first_publication, changed: changes.any?)
        assign_reading if reading
        @product.save!
        sync_variants
        sync_images
        sync_variant_images
        record_changes(first_publication, changes)

        outcome = first_publication ? :created : (changes.any? ? :updated : :unchanged)
        Result.new(outcome: outcome, changes: changes, product: @product)
      end
    end

    # A delisted listing keeps the availability its delisting left
    # ("discontinued", ProductSync#not_found): the older page does not open
    # it again, and its availability is no change to record.
    def keep_closing
      @data = @data.dup.tap { |data| data.availability = @product.availability } if @product.delisted?
    end

    # The listing was read now and found: a run of failed or "not found"
    # readings, a fetch a person asked for and a delisting end with it.
    def assign_reading
      @relisted = @product.delisted?
      @product.assign_attributes(
        last_scraped_at: @now, refetch_requested_at: nil,
        consecutive_failures: 0, consecutive_not_found: 0, not_found_counted_at: nil, last_error: nil, delisted_at: nil
      )
    end

    def assign_attributes(state, first_publication:, changed:)
      warnings = @data.warnings.map(&:to_h)
      severities = warnings.map { |warning| warning["severity"] }
      prices = @data.variants.filter_map(&:full_price)

      @product.assign_attributes(
        original_title: @data.title, studio: @data.studio, character: @data.character, franchise: @data.franchise,
        product_type: @data.product_type, scale: @data.scale, material: @data.material, description: @data.description,
        features: @data.features, edition_size: @data.edition_size, availability: @data.availability,
        release_date: @data.release_date, release_date_raw: @data.release_date_raw,
        release_date_precision: @data.release_date_precision, dimensions: @data.dimensions,
        packaging_dimensions: @data.packaging_dimensions, currency: @data.currency,
        stock_quantity: @data.stock_quantity,
        min_full_price: prices.min, max_full_price: prices.max,
        raw_data: @product.raw_data.slice("catalog", "previous_source_urls", "manual_import").merge("source_values" => @data.source_values, "page" => @data.raw),
        extraction_warnings: warnings,
        extraction_status: severities.include?("error") ? "partial" : "complete",
        content_hash: ContentState.digest(state)
      )
      @product.first_picture_at = [ @product.first_picture_at, picture_time ].compact.min
      @product.thumbnail_url = @data.images.find(&:primary)&.thumbnail_url || @product.thumbnail_url
      @product.published_at ||= publication_time
      @product.content_changed_at = @now if first_publication || changed

      needs_review = (severities & %w[review error]).any?
      # A human review stays valid until the content changes again.
      @product.reviewed_at = nil if changed
      @product.needs_review = needs_review && @product.reviewed_at.nil?
    end

    # The earliest upload among the card's picture, which the row still has
    # here, and the gallery's (FirstPicture). It moves earlier only.
    def picture_time
      FirstPicture.read(@product.supplier, external_id: @product.external_id, urls: [ @product.thumbnail_url, *FirstPicture.addresses(@data.images) ], now: @now)
    end

    # The feeds, /products, `latest` and `since` go by published_at. A
    # listing that is old at first sight takes its place in time there and
    # is delivered by none of them as new; every other listing is published
    # now, so that a reader who polls with `since` misses none.
    def publication_time = @product.old_at_first_sight? ? @product.first_picture_at : @now

    def sync_variants
      existing = @product.variants.index_by(&:variant_key)
      @data.variants.each do |variant|
        record = existing.delete(variant.key) || @product.variants.build(variant_key: variant.key)
        record.update!(
          external_id: variant.external_id, name: variant.name, options: variant.options, scale: variant.scale,
          full_price: variant.full_price, deposit_price: variant.deposit_price, remaining_balance: variant.remaining_balance,
          installment_plan: variant.installment_plan, currency: variant.currency, price_source: variant.price_source,
          dimensions: variant.dimensions, packaging_dimensions: variant.packaging_dimensions,
          availability: variant.availability, stock_quantity: variant.stock_quantity,
          position: variant.position, raw_data: variant.raw
        )
      end
      existing.each_value(&:destroy!)
      @product.variants.reset
    end

    def sync_images
      existing = @product.images.index_by(&:image_key)
      keep = @data.images.map(&:key)
      existing.each { |key, record| record.destroy! unless keep.include?(key) }
      # The flag goes off first where another image gets it: the "one primary image per product" index is checked per
      # statement. An image that keeps it is left alone: the records were read before this statement, still say it is
      # set, and would not write it again (#177).
      @product.images.where(primary: true).where.not(image_key: @data.images.find(&:primary)&.key).update_all(primary: false)

      @data.images.each do |image|
        record = existing[image.key] || @product.images.build(image_key: image.key)
        record.update!(
          external_id: image.external_id, original_url: image.original_url, source_url: image.source_url,
          zoom_url: image.zoom_url, thumbnail_url: image.thumbnail_url, position: image.position, primary: image.primary,
          width: image.width, height: image.height, alt_text: image.alt_text, content_hash: image.content_hash,
          content_type: image.content_type, byte_size: image.byte_size, url_origin: image.url_origin,
          verification_status: image.verification_status, last_verified_at: image.verified_at
        )
      end
      @product.images.reset
    end

    def sync_variant_images
      variants = @product.variants.index_by(&:variant_key)
      images = @product.images.index_by(&:image_key)
      wanted = @data.variants.flat_map { |variant| variant.image_keys.map { |key| [ variants[variant.key]&.id, images[key]&.id ] } }
                    .select { |variant_id, image_id| variant_id && image_id }.uniq

      current = ProductVariantImage.where(product_variant_id: variants.values.map(&:id))
      current.reject { |link| wanted.include?([ link.product_variant_id, link.product_image_id ]) }.each(&:destroy!)
      present = current.map { |link| [ link.product_variant_id, link.product_image_id ] }
      (wanted - present).each { |variant_id, image_id| ProductVariantImage.create!(product_variant_id: variant_id, product_image_id: image_id) }
    end

    def record_changes(first_publication, changes)
      if first_publication
        create_change("created", nil, nil, { "title" => @data.title, "variants" => @data.variants.size, "images" => @data.images.size })
      end
      create_change("relisted", "delisted_at", nil, nil) if @relisted
      changes.each { |change| create_change(change.change_type, change.field_name, change.previous_value, change.new_value) }
    end

    def create_change(type, field, previous, new)
      @product.changes_log.create!(sync_run: @sync_run, change_type: type, field_name: field, previous_value: previous, new_value: new, detected_at: @now)
    end
  end
end
