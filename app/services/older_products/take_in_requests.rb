module OlderProducts
  # The one writer of what a person asks for on the page "Take in for the
  # stock" (#51; docs/SHOPIFY.md, "Taken in for the stock"): stock_take_ins,
  # and nothing else. It reads no page of the supplier, asks the shop nothing
  # and links nothing: the hourly synchronisation reads the listings asked
  # for (Synchronization::StockListings), a job links what was confirmed
  # (StockTakeInJob, OlderProducts::TakeIn).
  #
  # Like the decisions about older products (OlderProducts::Decisions), a row
  # is taken only for what the page showed: it carries a signature, the rows
  # are worked out again under the same lock, and one that is another by then
  # is left alone.
  class TakeInRequests
    # saved: the StockTakeIns written. changed: how many rows were not what
    # the page showed. refused: { a row (TakeIns::Row) => why its choices make no pairs (BAD) }.
    Result = Data.define(:saved, :changed, :refused)
    # open: a variant nobody chose for. unknown: a choice the row does not
    # offer. twice: one variant of the listing for two of the shop's. none:
    # every variant left to the shop, so there is nothing to take in.
    BAD = %i[open unknown twice none].freeze
    # The choice "leave its stock to the shop".
    LEAVE = "leave".freeze

    # The block gives the rows as they are now (OlderProducts::TakeIns), read under the lock.
    def initialize(by:, &rows)
      raise ArgumentError, "Say who asks." if by.blank?

      @by = by.to_s
      @rows = rows
    end

    # Asks for the pages of the ticked rows' listings. seen: { the shop's ID
    # of a product => the signature its row had on the page }.
    def read(seen) = save(seen, %w[to_read]) { { state: "asked", pairs: {}, shown: {} } }

    # Has the ticked rows taken in: with the pairs code found, or, where it
    # did not find one for every variant, with a person's choices: { the
    # shop's ID of a product => { the shop's ID of a variant => a
    # variant_key, LEAVE or "" } }.
    def confirm(seen, choices = {})
      save(seen, %w[to_confirm to_pair]) do |row|
        pairs = row.stage == "to_confirm" ? row.pairs : chosen(row, choices[row.id].to_h)
        pairs.is_a?(Symbol) ? pairs : { state: "confirmed", pairs: pairs, shown: row.shown }
      end
    end

    private

    def save(seen, stages)
      result = Result.new(saved: [], changed: 0, refused: {})
      changed = 0
      ApplicationRecord.transaction do
        ApplicationRecord.connection.execute("SELECT pg_advisory_xact_lock(#{Decisions::LOCK.join(', ')})")
        rows = @rows.call
        seen.each do |id, signature|
          row = rows[id]
          next changed += 1 unless row && stages.include?(row.stage) && row.signature == signature

          given = yield(row)
          next result.refused[row] = given if given.is_a?(Symbol)

          result.saved << write(row, given)
        end
      end
      result.with(changed: changed)
    end

    def write(row, given)
      ask = StockTakeIn.find_or_initialize_by(shopify_product_id: row.id)
      ask.update!(supplier: row.group.verdict.classes.catalogue.supplier, card_external_id: row.card.external_id, product_title: row.group.title, units: row.units,
                  failures: 0, problem: nil, finished_at: nil, requested_by: @by, requested_at: Time.current, **given)
      ask
    end

    # The pairs a person chose, or why they are none (BAD).
    def chosen(row, choices)
      given = row.group.items.to_h { |item| [ item.shopify_variant_id, choices[item.shopify_variant_id].presence ] }
      return :open if given.value?(nil)

      pairs = given.reject { |_, choice| choice == LEAVE }
      return :none if pairs.empty?
      return :unknown if (pairs.values - row.listed.map(&:variant_key)).any?
      return :twice if pairs.values.uniq.size < pairs.size

      pairs
    end
  end
end
