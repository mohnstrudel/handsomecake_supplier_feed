module Stock
  module Storemate
    # Reads StoreMate's units over its API and keeps the answer beside the
    # uploads (#21; docs/SHOPIFY.md, "StoreMate over its API"). Nothing uses
    # it yet: no proposal, no stock file, no stock.
    #
    # It asks StoreMate once and writes storemate_uploads and
    # storemate_purchases, nothing else. A bad answer is refused as a whole:
    # the last good reading stays with its rows, and the refusal is kept as a
    # sentence. The same answer again moves the times of the reading alone.
    class Reading
      BY = "StoreMate's API".freeze
      # How far StoreMate's clock, or an answer kept on the way, may be from now.
      APART = 15.minutes

      # status: off, not_configured, busy, stored, unchanged or refused.
      Result = Data.define(:status, :message, :reading) do
        def initialize(status:, message:, reading: nil) = super
        # Worth a look: switched on, and nothing was read.
        def trouble? = %w[not_configured refused].include?(status)
      end

      def initialize(client: Client.new)
        @client = client
      end

      def call
        return Result.new(status: "off", message: "STOREMATE_READING is off: StoreMate was not asked.") unless FeedSettings.storemate_reading?
        return Result.new(status: "not_configured", message: "StoreMate was not asked: #{@client.missing.to_sentence} not set.") if @client.missing.any?

        ReadingLock.hold { |acquired| acquired ? read : Result.new(status: "busy", message: "Another reading of StoreMate is running: nothing was asked.") }
      end

      private

      def read
        keep(answer)
      rescue Refused => e
        refused(e.code, e.message)
      # An error nobody foresaw, by the name of its class: its message may
      # hold a value of the answer.
      rescue StandardError => e
        refused("error", "The reading broke off with an error (#{e.class.name}).")
      end

      def answer
        given = Answer.new(@client.purchased_units)
        apart = (Time.current - given.generated_at).abs
        raise Refused.new("not_now", "StoreMate's answer was not made now: its time is more than #{APART.in_minutes.to_i} minutes away.") if apart > APART

        given
      end

      def keep(answer)
        before = StoremateUpload.reading
        if before
          raise Refused.new("older", "StoreMate's answer is older than the last reading.") if answer.generated_at < before.generated_at
          raise Refused.new("empty", "StoreMate's answer has no unit, and the last reading had #{before.summary['units']}.") if answer.units_count.zero? && before.summary["units"].positive?
        end

        unchanged = before&.digest == answer.digest
        reading = unchanged ? before.tap { |kept| kept.update!(times(answer)) } : store(answer, before)
        EventLog.info("stock.storemate_reading", status: unchanged ? "unchanged" : "stored", reading: reading.id, purchases: reading.purchases_count, **answer.summary.symbolize_keys,
                      failed_sales: answer.failed_sales_count, sales_known: !answer.sales_known_until.nil?)
        Result.new(status: unchanged ? "unchanged" : "stored", message: unchanged ? "StoreMate says the same as at the last reading." : "StoreMate's units were read and kept.", reading: reading)
      end

      def times(answer)
        { generated_at: answer.generated_at, sales_known_until: answer.sales_known_until, failed_sales_count: answer.failed_sales_count, last_read_at: Time.current }
      end

      def store(answer, before)
        StoremateUpload.transaction do
          before&.pass!
          reading = StoremateUpload.create!(
            source: "api", state: "kept", uploaded_by: BY, digest: answer.digest, summary: answer.summary, purchases_count: answer.rows.size,
            newest_purchase_on: answer.rows.filter_map { |row| row[:purchased_on] }.max, sales_given: true, unlinked_sales: answer.unlinked_sales,
            unlinked_sales_titles: answer.unlinked_sales_titles, **times(answer)
          )
          answer.rows.each_slice(Intake::SLICE) { |rows| StorematePurchase.insert_all!(rows.map { |row| row.merge(storemate_upload_id: reading.id) }) }
          StoremateUpload.forget_old_readings!
          TableStatistics.refresh!(StorematePurchase)
          reading
        end
      end

      # One row for the same refusal hour after hour.
      def refused(code, message)
        EventLog.warn("stock.storemate_reading", status: "refused", reason: code)
        last = StoremateUpload.last_reading
        if last&.state == "refused" && last.refusal == message then last.update!(last_read_at: Time.current)
        else
          StoremateUpload.create!(source: "api", state: "refused", uploaded_by: BY, refusal: message, last_read_at: Time.current)
          StoremateUpload.forget_old_readings!
        end
        Result.new(status: "refused", message: message, reading: StoremateUpload.reading)
      end
    end
  end
end
