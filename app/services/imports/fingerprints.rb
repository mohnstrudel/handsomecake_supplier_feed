module Imports
  # The visual fingerprints of photos the content review approved before it
  # made them (docs/IMPORT.md, "A successor listing"):
  # bin/rails imports:fingerprints [LIMIT=100] [AFTER=<prepared image ID>].
  # Started by the operator, never by a schedule or a job.
  #
  # Which rows: prepared_images that are approved, have a sha256 and no
  # fingerprint of the current version (Images::Fingerprint::VERSION), of
  # prepared products that have a product of the shop (only those can be the
  # old side of a successor) and were not excluded for their content; by ID,
  # after AFTER, at most LIMIT (never more than MAX_LIMIT).
  #
  # * A row takes the fingerprint of another row with the same sha256 (the
  #   same bytes) without a request.
  # * Otherwise the file is fetched through Images::Download into a
  #   temporary file, with record: false: the supplier's Http::Client
  #   (allow-list, SSRF guard, robots policy, the image host's rate), and no
  #   product_images row is written. The file must be the one the row's
  #   verdict is of (Images::ReviewedFile: the row's SHA-256, or the file
  #   the origin names by the hash it stated at the review, which the
  #   supplier's CDN compressed again; #120), or it changed and nothing is
  #   stored. The write is one column, and only while the row is still
  #   about that file.
  # * It goes on after a file that is gone, changed, unreadable or failed to
  #   arrive, and counts each. A refusal by the image host (AGENTS.md, rule
  #   7) ends it at once: Result#refused.
  #
  # No model is asked, no decision made, no job queued and no file kept. A
  # fingerprint it writes changes the input of the step successor for an
  # open pair, so that the scheduled run weighs that pair again.
  class Fingerprints
    DEFAULT_LIMIT = 100
    MAX_LIMIT = 500
    # The exclusion of a product for what its images show (Steps::ReviewImages).
    CONTENT_EXCLUSION = "explicit_content".freeze
    # What became of a row: copied from a row with the same file (no
    # request), made from the fetched file, gone at the supplier, changed
    # since the review (nothing stored), unreadable for libvips, or the
    # download failed.
    OUTCOMES = %w[copied made gone changed unreadable failed].freeze

    # last_id: the last row that was dealt with, to go on with AFTER; left:
    # the rows after it that still have no fingerprint; refused: the image
    # host's refusal that ended the task, if it did.
    Result = Data.define(:counts, :last_id, :left, :refused)

    # The photos a fingerprint is made of: approved, with the file's hash, of
    # products in the shop that were not excluded for their content.
    def self.photos
      products = PreparedProduct.joins(:shop_product).where.not("prepared_products.exclusion_reasons @> ?", [ { code: CONTENT_EXCLUSION } ].to_json)
      PreparedImage.where(status: "approved", prepared_product_id: products.select(:id)).where.not(sha256: nil)
    end

    # Those that lack a fingerprint of the current version.
    def self.scope = photos.where("prepared_images.visual_hash IS NULL OR prepared_images.visual_hash NOT LIKE ?", current)

    def self.current = "#{PreparedImage.sanitize_sql_like(Images::Fingerprint::VERSION)}:%"

    def initialize(limit: DEFAULT_LIMIT, after: nil, processor: Images::Processor.new, download: ->(supplier) { Images::Download.new(supplier, record: false) })
      @limit = limit.to_i.clamp(1, MAX_LIMIT)
      @after = after.to_i
      @processor = processor
      @download = download
      @downloads = {}
    end

    def call
      counts = OUTCOMES.index_with(0)
      last_id = nil
      refused = nil
      rows.each do |row|
        counts[fill(row)] += 1
        last_id = row.id
      rescue Http::BlockedError, Http::RobotsDisallowedError => e
        refused = e.message
        break
      end

      left = self.class.scope.where("prepared_images.id > ?", last_id || @after).count
      EventLog.info("imports.fingerprints", **counts.symbolize_keys, last_id: last_id, left: left, refused: refused.present?)
      Result.new(counts: counts, last_id: last_id, left: left, refused: refused)
    end

    private

    def rows = self.class.scope.where("prepared_images.id > ?", @after).order(:id).limit(@limit).includes(product_image: { product: :supplier }).to_a

    def fill(row)
      known = PreparedImage.where(sha256: row.sha256).where("visual_hash LIKE ?", self.class.current).where.not(id: row.id).pick(:visual_hash)
      return store(row, known, "copied") if known

      image = row.product_image or return "gone"
      supplier = image.product.supplier
      (@downloads[supplier.id] ||= @download.call(supplier)).call(image) do |file|
        next "changed" unless Images::ReviewedFile.same?(row, file)

        store(row, @processor.fingerprint(file.path).to_s, "made")
      end
    rescue Http::BlockedError, Http::RobotsDisallowedError
      raise
    rescue Http::NotFoundError
      "gone"
    rescue Http::Error, Images::NotAnImageError
      "failed"
    rescue Images::Error
      "unreadable"
    end

    # Only while the row is still about that file.
    def store(row, text, outcome)
      PreparedImage.where(id: row.id, sha256: row.sha256).update_all(visual_hash: text).positive? ? outcome : "changed"
    end
  end
end
