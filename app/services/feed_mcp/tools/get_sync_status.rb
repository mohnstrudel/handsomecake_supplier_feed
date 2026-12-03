module FeedMcp
  module Tools
    # How fresh the feed is: per supplier the last successful synchronisation,
    # the latest run and how many products are waiting or need attention.
    class GetSyncStatus < Base
      RUN_FIELDS = %i[
        id mode trigger status started_at finished_at duration_ms catalog_scan_complete pages_scanned
        products_discovered products_created products_updated products_unchanged products_failed
        products_deferred errors_count
      ].freeze

      tool_name "get_sync_status"
      title "Get synchronisation status"
      description <<~TEXT.squish
        Reports per supplier when the catalogue was last synchronised successfully, the latest synchronisation
        run and how many products are published, still waiting for extraction (pending), failed or flagged for
        review. Use it to judge whether the feed is up to date before relying on list_product_changes. It only
        reports; it cannot start a synchronisation.
      TEXT
      read_only "Get synchronisation status"

      input_schema(
        type: "object",
        properties: { supplier: { type: %w[string null], description: "Supplier slug such as \"fnc\". Omit for all suppliers." } },
        additionalProperties: false
      )

      output_schema(
        type: "object",
        required: %w[suppliers generated_at],
        properties: {
          suppliers: {
            type: "array",
            items: {
              type: "object",
              required: %w[supplier last_successful_sync_at products],
              properties: {
                supplier: { type: "string" },
                name: { type: "string" },
                active: { type: "boolean", description: "False when the supplier is not synchronised at the moment." },
                last_successful_sync_at: NULLABLE_TIMESTAMP,
                last_content_change_at: NULLABLE_TIMESTAMP.merge(description: "The newest product publication or change."),
                latest_run: NULLABLE_OBJECT.merge(description: "The most recent run that was not skipped. status is running, succeeded, partial, failed, blocked or interrupted."),
                products: {
                  type: "object",
                  required: %w[published pending failed needs_review],
                  properties: {
                    published: { type: "integer", description: "Products with extracted details." },
                    pending: { type: "integer", description: "Discovered, details not extracted yet. They appear in list_product_changes once extracted." },
                    failed: { type: "integer", description: "Extraction failed so far; retried automatically." },
                    needs_review: { type: "integer", description: "Published with warnings a person should look at." },
                    delisted: { type: "integer" }
                  }
                }
              }
            }
          },
          generated_at: { type: "string", format: "date-time" }
        }
      )

      class << self
        private

        def run(supplier: nil)
          suppliers = (found = supplier!(supplier)) ? [ found ] : Supplier.order(:name).to_a
          products = Product.where(supplier_id: suppliers.map(&:id))
          counts = {
            published: products.published.group(:supplier_id).count,
            pending: products.pending.group(:supplier_id).count,
            failed: products.failed.group(:supplier_id).count,
            needs_review: products.needing_review.group(:supplier_id).count,
            delisted: products.where.not(delisted_at: nil).group(:supplier_id).count
          }
          last_changes = products.published.group(:supplier_id).maximum(:content_changed_at)

          {
            suppliers: suppliers.map { |record| entry(record, counts, last_changes) },
            generated_at: timestamp(Time.current)
          }
        end

        def entry(supplier, counts, last_changes)
          latest = supplier.sync_runs.where.not(status: "skipped").recent.first
          {
            supplier: supplier.slug,
            name: supplier.name,
            active: supplier.active,
            last_successful_sync_at: timestamp(supplier.last_successful_sync_at),
            last_content_change_at: timestamp(last_changes[supplier.id]),
            latest_run: latest && Api::V1::SyncRunSerializer.new(latest).as_json.slice(*RUN_FIELDS),
            products: counts.transform_values { |by_supplier| by_supplier.fetch(supplier.id, 0) }
          }
        end
      end
    end
  end
end
