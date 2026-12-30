module Imports
  module Automation
    # What the scheduled run's four writers do alike (Drafts, Activations,
    # Maintenances, Prices): how late in a run a product is still begun, and one
    # write with the outcome of its row (ScheduledAttempt). Which product is
    # written, what holds it back and what follows from an outcome (#decide)
    # is each writer's own; nothing here builds a client.
    module OneWrite
      # No product is begun later in a run: a dry run with a reading of the
      # listing and a write must end before the Scheduler ends the dyno, also
      # with the time box at its longest.
      LATEST_START = 45.minutes

      private

      def over_time?
        elapsed = @elapsed.call
        elapsed > FeedSettings.import_automation_max_runtime_seconds || elapsed > LATEST_START.to_i
      end

      # The write the block makes. attempt: its row, just committed, outside
      # any transaction: it is there also when the process dies during the
      # write. Its outcome in the ensure: the push the write returned or
      # recorded, failed where the write raised or the shop's client met an
      # error (#88); a signal leaves it open for the next run.
      def with_outcome(attempt)
        @run.save!

        push = error = nil
        begin
          push = yield
        rescue SignalException
          signalled = true
          raise
        rescue StandardError => e
          error = e
        ensure
          attempt.finish!(push || recorded(attempt), now: @now.call, failed: error.present? || @writer.client&.error.present?) unless signalled
        end
        decide(attempt.prepared_product, push, error)
      end

      # The write of this product the push recorded when it raised.
      def recorded(attempt) = attempt.prepared_product.shop_pushes.written.where("id > ?", attempt.preview_id).order(:id).last

      def log_write(event, prepared, push, error)
        EventLog.public_send(
          push&.status == "done" ? :info : :warn, event,
          run: @run.id, prepared_product: prepared.id, status: push&.status || "error", error: error&.class&.name,
          steps: push&.steps.to_a.map { |step| "#{step['name']}:#{step['status']}" }
        )
      end

      # How the write broke, in the words of the run's note: it raised, the
      # shop's client met an error, or the push says that it failed. nil for
      # every other outcome.
      def breakage(push, error)
        met = @writer.client&.error
        return "broke off (#{error.class.name})" if error
        return "met an error of the shop (#{met.class.name})" if met

        "failed" if push&.status.nil? || push.status == "failed"
      end
    end
  end
end
