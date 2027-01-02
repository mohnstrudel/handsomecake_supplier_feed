module Stock
  module Storemate
    # Reads StoreMate's units over its API and keeps the answer beside the
    # uploads (#21; docs/SHOPIFY.md, "StoreMate over its API"). Where a person
    # chose the API as the source, the proposals at a take-over and the
    # stock files rest on the kept reading (StoremateUpload.in_force).
    #
    # It asks StoreMate once and writes storemate_uploads,
    # storemate_purchases and the warehouse decisions taken over from the
    # uploads (StoremateWarehouse.take_names_over!), nothing else. A bad
    # answer is refused as a whole: the last good reading stays with its rows,
    # and the refusal is kept as a sentence. The same answer again moves the
    # times of the reading alone.
    #
    # An answer far from the kept reading (Figures#far_from?) waits for a
    # person, and the kept one stays in force: #use takes it, #leave does not.
    # The next good answer takes the place of the waiting one. One a person
    # left alone does not wait again while StoreMate says the same.
    class Reading
      BY = "StoreMate's API".freeze
      # How far StoreMate's clock, or an answer kept on the way, may be from now.
      APART = 15.minutes

      # status: off, not_configured, busy, stored, unchanged, waiting, left or
      # refused. reading: the kept one, or the one that waits or was left.
      Result = Data.define(:status, :message, :reading) do
        def initialize(status:, message:, reading: nil) = super
        # Worth a look: switched on, and nothing was read.
        def trouble? = %w[not_configured refused].include?(status)
      end

      def initialize(client: Client.new)
        @client = client
      end

      # With a block, the block is given the reading to call, under the lock
      # and only where StoreMate would be asked (CountedReading).
      def call(&around)
        return Result.new(status: "off", message: "STOREMATE_READING is off: StoreMate was not asked.") unless FeedSettings.storemate_reading?
        return Result.new(status: "not_configured", message: "StoreMate was not asked: #{@client.missing.to_sentence} not set.") if @client.missing.any?

        ReadingLock.hold do |acquired|
          next Result.new(status: "busy", message: "Another reading of StoreMate is running: nothing was asked.") unless acquired

          around ? around.call(method(:read)) : read
        end
      end

      # A person's word on the reading that waits, by the ID their page showed:
      # taken in place of the kept one, or left alone. Returns it, or nil
      # where another reading runs or it does not wait any more: nothing
      # changed then.
      def use(id, by:) = answered(id) { |reading| reading.keep!(by: by) }
      def leave(id, by:) = answered(id) { |reading| reading.leave!(by: by) }

      private

      def answered(id)
        ReadingLock.hold do |acquired|
          reading = StoremateUpload.waiting if acquired
          next unless reading && reading.id == id

          yield reading
          StoremateUpload.forget_old_readings!
          EventLog.info("stock.storemate_reading_answered", reading: reading.id, state: reading.state)
          reading
        end
      end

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

      MESSAGES = {
        "stored" => "StoreMate's units were read and kept.", "unchanged" => "StoreMate says the same as at the last reading.",
        "waiting" => "StoreMate's units were read. They are far from the last reading, so they wait for a person on the page \"Purchases\". The last reading stays in force.",
        "left" => "StoreMate says the same as in the reading a person left alone. The reading before it stays in force."
      }.freeze
      private_constant :MESSAGES

      def keep(answer)
        kept, waiting, left = StoremateUpload.reading, StoremateUpload.waiting, StoremateUpload.left_alone
        check!(answer, kept, [ kept, waiting, left ].compact)
        reading = StoremateUpload.transaction { again(answer, [ kept, waiting, left ].compact, waiting) || store(answer, kept, waiting) }
        status = { "waiting" => "waiting", "left" => "left" }.fetch(reading.state) { reading.id == kept&.id ? "unchanged" : "stored" }
        EventLog.info("stock.storemate_reading", status: status, reading: reading.id, purchases: reading.purchases_count, **answer.summary.symbolize_keys,
                      failed_sales: answer.failed_sales_count, sales_known: !answer.sales_known_until.nil?)
        Result.new(status: status, message: MESSAGES.fetch(status), reading: reading)
      end

      def check!(answer, kept, good)
        raise Refused.new("older", "StoreMate's answer is older than the last reading.") if good.any? { |reading| answer.generated_at < reading.generated_at }
        return unless kept && answer.units_count.zero? && kept.summary["units"].positive?

        raise Refused.new("empty", "StoreMate's answer has no unit, and the last reading had #{kept.summary['units']}.")
      end

      # The reading that said the same, with the times of this answer, or nil.
      # One that waited while StoreMate is back at another one no longer waits.
      def again(answer, good, waiting)
        same = good.find { |reading| reading.digest == answer.digest } or return
        waiting.pass! if waiting && same != waiting
        same.update!(times(answer))
        # Also here: the release that kept it may have been one that took none over.
        StoremateWarehouse.take_names_over!(same) if same.rows?
        same
      end

      def times(answer)
        { generated_at: answer.generated_at, sales_known_until: answer.sales_known_until, failed_sales_count: answer.failed_sales_count, last_read_at: Time.current }
      end

      # The new reading waits until the two are compared, both by the
      # decisions about the warehouses as they are now.
      def store(answer, kept, waiting)
        waiting&.pass!
        reading = StoremateUpload.create!(
          source: "api", state: "waiting", uploaded_by: BY, digest: answer.digest, summary: answer.summary, purchases_count: answer.rows.size,
          newest_purchase_on: answer.rows.filter_map { |row| row[:purchased_on] }.max, sales_given: true, unlinked_sales: answer.unlinked_sales,
          unlinked_sales_titles: answer.unlinked_sales_titles, **times(answer)
        )
        answer.rows.each_slice(Intake::SLICE) { |rows| StorematePurchase.insert_all!(rows.map { |row| row.merge(storemate_upload_id: reading.id) }) }
        StoremateWarehouse.take_names_over!(reading)
        reading.keep! unless kept && Figures.new(reading).far_from?(Figures.new(kept))
        StoremateUpload.forget_old_readings!
        TableStatistics.refresh!(StorematePurchase)
        reading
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
