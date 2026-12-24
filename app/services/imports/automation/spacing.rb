module Imports
  module Automation
    # The distance of side products (#121; the owner's wish, 2026-12-23,
    # that side products are not published several in a row; docs/IMPORT.md,
    # "The distance of side products"): whether the scheduled run may create
    # a side product now. It reads the database and nothing else, and it
    # only holds back: it never makes the run create anything.
    #
    # The rule holds once a person sorted a franchise as main
    # (Imports::Standing.any_main?); until then every product goes as
    # before. Then a side product may go where one holds:
    #
    # * no side product went out in the last 24 hours (SIDE_EVERY), or
    # * at least 3 main products (MAINS_BETWEEN) were created after the
    #   last side one.
    #
    # What went out: the products the import created (shop_products with
    # the origin "created", by created_at then ID), the scheduled run's and
    # people's alike. A product the shop had before does not count: its row
    # says when it was linked. Whether a row is main or side is read now,
    # through Imports::Standing, so a franchise a person sorts anew counts
    # as what it is. In doubt, more distance: an attempt of the run whose
    # outcome is not known (scheduled_drafts open, failed or unknown,
    # without a link) counts where it was a side product, and does not
    # count where it was a main one.
    #
    # The numbers are part of the rule, each with a spec per boundary. They
    # are no settings: no value means "no distance" or "no end".
    class Spacing
      MAINS_BETWEEN = 3
      SIDE_EVERY = 24.hours
      # After so long a side product that waits for its turn is a person's
      # to decide (DraftWait, DraftCheck: side_waited_out).
      WAIT_LIMIT = 14.days

      # The gate at one moment. in_force: the rule holds. last_side_at: when
      # the last side product of the last 24 hours went out (nil: none).
      # mains_since: the main products created after it. A walk over the
      # candidates (DraftCheck#verdicts) lets a product through with #pass,
      # so that of several side products in line one goes and the rest wait.
      class Gate
        attr_reader :last_side_at, :mains_since

        def initialize(in_force:, now:, last_side_at: nil, mains_since: 0)
          @in_force = in_force
          @now = now
          @last_side_at = last_side_at
          @mains_since = mains_since
          @ahead = false
        end

        def in_force? = @in_force

        # Whether a side product may go now.
        def open? = !@in_force || @last_side_at.nil? || @mains_since >= MAINS_BETWEEN

        # The side product in the way is one the walk let through before
        # this one, not one that was created.
        def ahead? = @ahead

        # How many main products are still missing before the next side one.
        def mains_missing = [ MAINS_BETWEEN - @mains_since, 0 ].max

        # When the day after the last side product is over.
        def open_at = @last_side_at && @last_side_at + SIDE_EVERY

        # A product the walk lets through: it counts as created.
        def pass(standing)
          return unless @in_force

          if standing.side?
            @last_side_at = @now
            @mains_since = 0
            @ahead = true
          else
            @mains_since += 1
          end
        end
      end

      def initialize(now: Time.current)
        @now = now
      end

      def gate
        return Gate.new(in_force: false, now: @now) unless Imports::Standing.any_main?

        created = created_since(@now - SIDE_EVERY)
        last = created.rindex { |_at, standing| standing.side? }
        doubt = doubtful_side_since(@now - SIDE_EVERY)
        if doubt && (last.nil? || doubt >= created[last].first)
          Gate.new(in_force: true, now: @now, last_side_at: doubt, mains_since: created.count { |at, standing| standing.main? && at > doubt })
        elsif last
          Gate.new(in_force: true, now: @now, last_side_at: created[last].first, mains_since: created.drop(last + 1).count { |_at, standing| standing.main? })
        else
          Gate.new(in_force: true, now: @now)
        end
      end

      private

      # [[created at, its standing now]] of the products the import created
      # after the moment, oldest first. A product created exactly 24 hours
      # ago is a day old and no longer in it.
      def created_since(from)
        ShopProduct.where(origin: "created").where("shop_products.created_at > ?", from).includes(prepared_product: :franchise).order(:created_at, :id)
                   .map { |row| [ row.created_at, Imports::Standing.of(row.prepared_product) ] }
      end

      # When the run last set out to create a side product and nobody knows
      # what came of it: the product may be in the shop.
      def doubtful_side_since(from)
        ScheduledDraft.open.or(ScheduledDraft.doubtful).where("scheduled_drafts.started_at > ?", from)
                      .where.not(prepared_product_id: ShopProduct.select(:prepared_product_id)).includes(prepared_product: :franchise)
                      .select { |attempt| Imports::Standing.of(attempt.prepared_product).side? }.map(&:started_at).max
      end
    end
  end
end
