require "weakref"

module Admin
  # The comparison of the shop's older products with the supplier's catalogue
  # (OlderProducts::Classes), worked out one at a time in a process (#165;
  # docs/SHOPIFY.md, "One comparison at a time"). It reads both sides whole,
  # and the web dyno, which runs the jobs as well, has no memory for three of
  # them at once.
  #
  # Whoever asks while another one is worked out waits, WAIT at most, and is
  # given that same comparison where nothing it was read from changed since.
  # Whether anything did is asked of the database each time (.stamp): every
  # row of TABLES, by its version. So nothing is shared past a change of the
  # data, also not within a second, and a save under its lock sees what is
  # there then. Nothing is kept alive for it either: a comparison goes with
  # the last request that has it, and none is given after SHARED_FOR, since a
  # walk of the catalogue ends to count by the time alone.
  module InventoryTurn
    # Shorter than Heroku's router waits (30 seconds). A comparison takes about a second.
    WAIT = 8.seconds
    # A job has nobody waiting for it.
    WAIT_OF_JOB = 2.minutes
    SHARED_FOR = 10.seconds

    # Every table a comparison is read from.
    TABLES = %w[
      suppliers shop_inventory_readings shop_inventory_items shop_product_sightings shop_products shop_variants prepared_products prepared_product_sources successor_candidates
      products catalog_walks catalog_cards vendor_decisions older_product_decisions franchise_aliases franchise_characters shop_pictures card_pictures model_comparisons
    ].freeze
    # A row that is written gets another version (xmin), and mostly another place (ctid).
    STAMP = "SELECT #{TABLES.map { |table| "(SELECT concat(count(*), ':', sum(hashtextextended(xmin::text || ctid::text, 0))) FROM #{table})" }.join(', ')}".freeze

    # Another comparison took longer than whoever asked could wait.
    class Busy < StandardError; end

    Shared = Data.define(:key, :at, :comparison)
    TURN = Concurrent::Semaphore.new(1)

    module_function

    # of: the ID of the shop's reading. The block works the comparison out.
    def fetch(of, wait: WAIT)
      raise Busy, "Another comparison is being worked out" unless TURN.try_acquire(1, wait.to_f)

      begin
        # Not from the query cache: what this request read before may be older than the stamp.
        ApplicationRecord.uncached do
          key = [ of, stamp ]
          shared(key) || yield.tap do |comparison|
            # All of it while it has the turn: the classes are what takes the memory.
            comparison.verdicts
            @last = Shared.new(key: key, at: Time.current, comparison: WeakRef.new(comparison))
          end
        end
      ensure
        TURN.release
      end
    end

    def shared(key)
      return unless @last&.key == key && @last.at.between?(SHARED_FOR.ago, Time.current)

      @last.comparison.__getobj__
    rescue WeakRef::RefError
      nil
    end

    def stamp = ApplicationRecord.connection.select_rows(STAMP, "Comparison's stamp").first
  end
end
