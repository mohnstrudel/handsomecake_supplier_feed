module Api
  module V1
    class SyncRunSerializer
      def initialize(run)
        @run = run
      end

      def as_json(*)
        {
          id: @run.id,
          supplier: @run.supplier.slug,
          mode: @run.mode,
          trigger: @run.trigger,
          status: @run.status,
          started_at: @run.started_at.utc.iso8601,
          finished_at: @run.finished_at&.utc&.iso8601,
          duration_ms: @run.duration_ms,
          catalog_scan_complete: @run.catalog_scan_complete,
          pages_scanned: @run.pages_scanned,
          products_discovered: @run.products_discovered,
          products_created: @run.products_created,
          products_updated: @run.products_updated,
          products_unchanged: @run.products_unchanged,
          products_failed: @run.products_failed,
          products_deferred: @run.products_deferred,
          requests_count: @run.requests_count,
          errors_count: @run.errors_count,
          checkpoint_before: @run.checkpoint_before,
          checkpoint_after: @run.checkpoint_after,
          error_summary: @run.error_summary
        }
      end
    end
  end
end
