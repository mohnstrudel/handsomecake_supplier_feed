module Synchronization
  # The persisted result of the last *complete* catalog scan
  # (suppliers.last_sync_checkpoint). A product counts as "confirmed" when it
  # was first seen no later than that scan finished, which makes it a reliable
  # boundary for the next incremental scan. Products discovered by a scan that
  # did not complete are deliberately not confirmed.
  class Checkpoint
    VERSION = 1
    BOUNDARY_SIZE = 40

    attr_reader :data

    def self.build(completed_at:, catalog_url:, mode:, pages_scanned:, identities:, sync_run_id:)
      new(
        "version" => VERSION,
        "completed_at" => completed_at.utc.iso8601(6),
        "catalog_url" => catalog_url,
        "mode" => mode,
        "pages_scanned" => pages_scanned,
        "newest_identity" => identities.first,
        "boundary_identities" => identities.first(BOUNDARY_SIZE),
        "sync_run_id" => sync_run_id
      )
    end

    def initialize(data)
      @data = data.is_a?(Hash) ? data : {}
    end

    def present? = completed_at.present?
    def blank? = !present?

    def completed_at
      value = data["completed_at"]
      value.present? ? Time.zone.parse(value) : nil
    rescue ArgumentError
      nil
    end

    def boundary_identities = Array(data["boundary_identities"])

    def confirmed?(product)
      present? && product.first_seen_at <= completed_at
    end

    def to_h = data
  end
end
