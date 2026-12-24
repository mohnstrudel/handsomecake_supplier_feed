module FeedMcp
  module Tools
    # One product in full, in the representation of the REST API's "full" view
    # (Api::V1::ProductSerializer), plus its most recent recorded changes.
    class GetProduct < Base
      RECENT_CHANGES = 10

      DIMENSIONS = {
        type: %w[object null],
        description: "Centimetres as decimal strings by axis (height, width, depth, length); \"unlabeled\" lists values the supplier gave without naming the axis."
      }.freeze

      VARIANT = {
        type: "object",
        required: %w[id name full_price currency],
        properties: {
          id: { type: "integer" },
          key: { type: "string", description: "Stable key of the variant within the product." },
          external_id: NULLABLE_STRING,
          name: { type: "string" },
          options: { type: "object", description: "The supplier's option names and values that define this variant." },
          scale: NULLABLE_STRING,
          full_price: NULLABLE_MONEY.merge(description: "The complete purchase price as a decimal string. Null when the supplier did not state it: do not derive it from the deposit."),
          deposit_price: NULLABLE_MONEY.merge(description: "Pre-order deposit. A payment option, not a price of its own."),
          remaining_balance: NULLABLE_MONEY,
          installment_plan: { type: "array", description: "Instalment payments, when the supplier offers them. Payment options are not variants." },
          currency: NULLABLE_STRING.merge(description: "ISO 4217 code of this variant's prices. Null when not stated: do not assume one."),
          availability: NULLABLE_STRING,
          dimensions_cm: DIMENSIONS,
          image_ids: { type: "array", items: { type: "integer" }, description: "Images that belong to this variant only. Empty when the gallery is shared by all variants." },
          price_source: NULLABLE_STRING.merge(description: "Where the full price was read from.")
        }
      }.freeze

      IMAGE = {
        type: "object",
        required: %w[id url position primary],
        properties: {
          id: { type: "integer" },
          url: { type: "string", description: "The image in original resolution on the supplier's CDN." },
          position: { type: "integer", description: "Gallery order, starting at 0." },
          primary: { type: "boolean" },
          alt: NULLABLE_STRING,
          width: NULLABLE_INTEGER.merge(description: "Pixels. Null when unknown: images are verified, not downloaded."),
          height: NULLABLE_INTEGER,
          variant_ids: { type: "array", items: { type: "integer" } },
          verification_status: { type: "string", description: "\"verified\": a request confirmed that the URL exists." },
          url_origin: { type: "string" },
          page_url: NULLABLE_STRING,
          zoom_url: NULLABLE_STRING,
          thumbnail_url: NULLABLE_STRING,
          content_type: NULLABLE_STRING,
          byte_size: NULLABLE_INTEGER,
          last_verified_at: NULLABLE_TIMESTAMP
        }
      }.freeze

      PRODUCT = {
        type: "object",
        required: %w[id supplier source_url extraction_status variants images],
        properties: {
          id: { type: "integer" },
          supplier: { type: "string" },
          external_id: NULLABLE_STRING.merge(description: "The supplier's own product id."),
          title: NULLABLE_STRING.merge(description: "The supplier's original title."),
          studio: NULLABLE_STRING,
          character: NULLABLE_STRING,
          franchise: NULLABLE_STRING,
          product_type: NULLABLE_STRING,
          scale: NULLABLE_STRING,
          material: NULLABLE_STRING,
          availability: { type: "string", enum: Product::AVAILABILITIES },
          release_date_raw: NULLABLE_STRING.merge(description: "The release estimate as the supplier wrote it."),
          release_date: { type: %w[string null], format: "date", description: "Last day of the stated period, e.g. 2027-09-30 for \"Q3 2027\"; see release_date_precision." },
          release_date_precision: NULLABLE_STRING.merge(description: "How exact release_date is: day, month, quarter, half, year or range. Anything but \"day\" is a period, not an exact date."),
          edition_size: NULLABLE_INTEGER.merge(description: "Number of pieces of a limited edition. Null when not stated."),
          dimensions_cm: DIMENSIONS,
          packaging_dimensions_cm: DIMENSIONS,
          features: { type: "array", items: { type: "string" } },
          description: NULLABLE_STRING,
          variants: { type: "array", items: VARIANT, description: "The physical versions that can be bought. Deposits and instalments are payment options of a variant." },
          images: { type: "array", items: IMAGE, description: "The gallery in the supplier's order." },
          source_url: { type: "string" },
          extraction_status: { type: "string", enum: Product::EXTRACTION_STATUSES, description: "\"pending\" or \"failed\": details are not available yet." },
          extraction_warnings: { type: "array", items: { type: "object" }, description: "What could not be read reliably. The affected values are null." },
          needs_review: { type: "boolean" },
          first_seen_at: NULLABLE_TIMESTAMP,
          first_picture_at: NULLABLE_TIMESTAMP.merge(description: Base::FIRST_PICTURE),
          published_at: NULLABLE_TIMESTAMP,
          content_changed_at: NULLABLE_TIMESTAMP,
          last_scraped_at: NULLABLE_TIMESTAMP,
          delisted_at: NULLABLE_TIMESTAMP.merge(description: "Set when the supplier no longer lists the product."),
          source_values: { type: "object", description: "The supplier's original values before normalisation." }
        }
      }.freeze

      CHANGE = {
        type: "object",
        required: %w[change_type detected_at],
        properties: {
          id: { type: "integer" },
          product_id: { type: "integer" },
          change_type: { type: "string", enum: ProductChange::TYPES },
          field: NULLABLE_STRING,
          previous_value: {},
          new_value: {},
          detected_at: { type: "string", format: "date-time" },
          sync_run_id: NULLABLE_INTEGER
        }
      }.freeze

      tool_name "get_product"
      title "Get one product in full"
      description <<~TEXT.squish
        Returns one product with everything the feed knows: attributes, dimensions, release estimate, edition
        size, all variants with full price, deposit and currency, the image gallery as URLs in original
        resolution, extraction warnings and the latest recorded changes. `id` is the feed's own product id, the
        number in the admin URL /admin/products/<id> and the id that list_product_changes returns. Null values
        mean the supplier did not state them.
      TEXT
      read_only "Get one product in full"

      input_schema(
        type: "object",
        properties: { id: { type: "integer", minimum: 1, description: "Feed product id, e.g. 3." } },
        required: %w[id],
        additionalProperties: false
      )

      output_schema(
        type: "object",
        required: %w[product recent_changes],
        properties: {
          product: PRODUCT,
          recent_changes: { type: "array", items: CHANGE, description: "The latest recorded changes, newest first (at most #{RECENT_CHANGES})." }
        }
      )

      class << self
        private

        def run(id:)
          product = Api::ProductQuery.find(id)
          {
            product: Api::V1::ProductSerializer.new(product, view: "full").as_json,
            recent_changes: product.changes_log.limit(RECENT_CHANGES).map { |change| Api::V1::ChangeSerializer.new(change).as_json }
          }
        rescue ActiveRecord::RecordNotFound
          raise ToolError, "There is no product with id #{id.to_i}. Use an id returned by list_product_changes."
        end
      end
    end
  end
end
