module FeedMcp
  module Tools
    # The delta feed: published products in the order in which they were first
    # published or last changed (products.content_changed_at, oldest first).
    #
    # The cursor is the consumer's bookmark. It is returned on every page,
    # including the last and an empty one, so a consumer that stores it never
    # has to work with timestamps of its own. Changes younger than the settle
    # time are held back: a transaction stamps content_changed_at a moment
    # before it commits, and a row that becomes visible behind a cursor would
    # never be delivered.
    class ListProductChanges < Base
      ORDER_COLUMN = "content_changed_at".freeze
      ORDER = "content_changed_at asc, id asc".freeze
      BEGINNING = Time.at(0).utc.freeze

      tool_name "list_product_changes"
      title "List new and changed products"
      description <<~TEXT.squish
        Lists products that were published for the first time or whose content changed (price, availability,
        release date, variants, gallery, attributes, delisting), oldest change first. Returns compact entries
        without description and gallery; call get_product for the full data of an entry. Always returns
        next_cursor: pass it as `cursor` on the next call to continue exactly where this call ended. When
        has_more is true, call again right away with that cursor. When it is false you have everything up to
        now; keep the cursor for the next run. A product appears again when it changes again. Products whose
        details have not been extracted yet are not listed.
      TEXT
      read_only "List new and changed products"

      input_schema(
        type: "object",
        properties: {
          cursor: { type: %w[string null], description: "The next_cursor of the previous call, unchanged." },
          since: {
            type: %w[string null], format: "date-time",
            description: "ISO 8601 timestamp such as 2026-12-01T00:00:00Z. Only for a first call without a cursor: " \
                         "lists products published or changed at or after that time. Without cursor and since, " \
                         "the listing starts with the oldest product."
          },
          supplier: { type: %w[string null], description: "Supplier slug such as \"fnc\". Omit for all suppliers." },
          limit: { type: %w[integer null], minimum: 1, maximum: 100, description: "Products per call. Default 25, at most 100." }
        },
        additionalProperties: false
      )

      output_schema(
        type: "object",
        required: %w[products count has_more next_cursor],
        properties: {
          products: {
            type: "array",
            items: {
              type: "object",
              required: %w[id supplier content_changed_at change_types],
              properties: {
                id: { type: "integer", description: "Feed product id. Pass it to get_product." },
                supplier: { type: "string" },
                external_id: NULLABLE_STRING.merge(description: "The supplier's own product id."),
                title: NULLABLE_STRING,
                source_url: { type: "string" },
                availability: { type: "string", enum: Product::AVAILABILITIES },
                extraction_status: { type: "string", enum: Product::EXTRACTION_STATUSES, description: "\"partial\": some data could not be read; see needs_review." },
                needs_review: { type: "boolean" },
                delisted_at: NULLABLE_TIMESTAMP.merge(description: "Set when the supplier no longer lists the product."),
                first_picture_at: NULLABLE_TIMESTAMP.merge(description: Base::FIRST_PICTURE),
                published_at: NULLABLE_TIMESTAMP.merge(description: "When the feed first published the product. For a listing that was already old when the feed first saw it, first_picture_at: it is delivered once as \"created\", but it is no news."),
                content_changed_at: { type: "string", format: "date-time" },
                variant_count: { type: "integer" },
                image_count: { type: "integer" },
                min_full_price: NULLABLE_MONEY,
                max_full_price: NULLABLE_MONEY,
                currency: NULLABLE_STRING.merge(description: "ISO 4217 code of the prices. Null when the supplier did not state one."),
                change_types: {
                  type: "array", items: { type: "string", enum: ProductChange::TYPES },
                  description: "What was recorded for this product after the position of your cursor. \"created\" marks a new product."
                }
              }
            }
          },
          count: { type: "integer" },
          has_more: { type: "boolean", description: "True when more entries are waiting: call again with next_cursor." },
          next_cursor: { type: "string", description: "Always present. Store it and pass it as cursor on the next call." },
          limit: { type: "integer" },
          order: { type: "string" },
          changes_until: { type: "string", format: "date-time", description: "Changes up to this moment are included." }
        }
      )

      class << self
        private

        def run(cursor: nil, since: nil, supplier: nil, limit: nil)
          raise ToolError, "Pass either cursor or since, not both: the cursor already holds the position." if cursor && since

          horizon = FeedSettings.mcp_change_settle_seconds.seconds.ago
          start = cursor || Api::CursorPaginator.cursor_at(order_column: ORDER_COLUMN, value: since ? time(since) : BEGINNING, direction: :asc)
          scope = Api::ProductQuery.new(supplier: supplier!(supplier)).scope.published.where(content_changed_at: ..horizon).includes(:supplier)
          paginator = Api::CursorPaginator.new(scope, order_column: ORDER_COLUMN, limit: page_size(limit), cursor: start, direction: :asc)
          position = paginator.position
          page = paginator.page

          {
            products: entries(page.records, position),
            count: page.records.size,
            has_more: page.has_more,
            next_cursor: page.resume_cursor,
            limit: page.limit,
            order: ORDER,
            changes_until: timestamp(horizon)
          }
        rescue Api::CursorPaginator::InvalidCursor
          raise ToolError, "The cursor is not valid. Pass the next_cursor of an earlier list_product_changes call unchanged, or start over with `since`."
        end

        def page_size(limit)
          [ limit || FeedSettings.api_page_size_default, FeedSettings.api_page_size_max ].min
        end

        def time(value)
          Api::Timestamp.parse(value)
        rescue ArgumentError
          raise ToolError, "since must be an ISO 8601 timestamp, for example 2026-12-01T00:00:00Z."
        end

        def entries(products, position)
          ids = products.map(&:id)
          variants = ProductVariant.where(product_id: ids).group(:product_id).count
          images = ProductImage.where(product_id: ids).group(:product_id).count
          changes = change_types(ids, position)

          products.map do |product|
            {
              id: product.id,
              supplier: product.supplier.slug,
              external_id: product.external_id,
              title: product.original_title,
              source_url: product.source_url,
              availability: product.availability,
              extraction_status: product.extraction_status,
              needs_review: product.needs_review,
              delisted_at: timestamp(product.delisted_at),
              first_picture_at: timestamp(product.first_picture_at),
              published_at: timestamp(product.published_at),
              content_changed_at: timestamp(product.content_changed_at),
              variant_count: variants.fetch(product.id, 0),
              image_count: images.fetch(product.id, 0),
              min_full_price: Api::V1::ProductSerializer.money(product.min_full_price),
              max_full_price: Api::V1::ProductSerializer.money(product.max_full_price),
              currency: product.currency,
              change_types: changes.fetch(product.id, [])
            }
          end
        end

        # The kinds of change recorded behind the cursor's position, per product.
        # The same row comparison as the listing itself, so a change the consumer
        # already received with an earlier page is not reported a second time.
        def change_types(product_ids, position)
          return {} if product_ids.empty?

          table = ProductChange.arel_table
          recorded = Arel::Nodes::Grouping.new([ table[:detected_at], table[:product_id] ])
          cursor = Arel::Nodes::Grouping.new(position.map { |value| Arel::Nodes.build_quoted(value) })
          ProductChange.where(product_id: product_ids).where(Arel::Nodes::GreaterThan.new(recorded, cursor))
                       .distinct.pluck(:product_id, :change_type)
                       .group_by(&:first)
                       .transform_values { |rows| rows.map(&:last).sort_by { |type| ProductChange::TYPES.index(type) } }
        end
      end
    end
  end
end
