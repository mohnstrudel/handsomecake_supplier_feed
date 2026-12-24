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
    # outcome is not known (scheduled_drafts open, failed or unknown, of a
    # product the import did not link as created) counts where it was a
    # side product, and does not count where it was a main one.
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
      # the last side product of the last 24 hours went out (nil: none), and
      # last_side what that was: :created (a product the import created),
      # :attempt (an attempt of the run whose outcome nobody knows) or
      # :ahead (a product in line before this one, which a walk let
      # through). mains_created: the main products created after it;
      # mains_ahead: the main products in line a walk let through, which
      # are not created yet. A sentence says of each only what it is.
      #
      # A walk over the candidates (DraftCheck#verdicts) lets a product
      # through with #pass, so that of several side products in line one
      # goes and the rest wait.
      class Gate
        attr_reader :last_side_at, :last_side, :mains_created, :mains_ahead

        def initialize(in_force:, now:, last_side_at: nil, last_side: nil, mains_created: 0)
          @in_force = in_force
          @now = now
          @last_side_at = last_side_at
          @last_side = last_side
          @mains_created = mains_created
          @mains_ahead = 0
        end

        def in_force? = @in_force

        # The main products after the last side one: created, and in line.
        def mains_since = @mains_created + @mains_ahead

        # Whether a side product may go now.
        def open? = !@in_force || @last_side_at.nil? || mains_since >= MAINS_BETWEEN

        # The side product in the way is one the walk let through before
        # this one, not one that was created.
        def ahead? = @last_side == :ahead

        # The side product in the way is an attempt nobody knows the outcome of.
        def attempt? = @last_side == :attempt

        # How many main products are still missing before the next side one.
        def mains_missing = [ MAINS_BETWEEN - mains_since, 0 ].max

        # When the day after the last side product is over.
        def open_at = @last_side_at && @last_side_at + SIDE_EVERY

        # A product the walk lets through: it stands in line before the next.
        def pass(standing)
          return unless @in_force

          if standing.side?
            @last_side_at = @now
            @last_side = :ahead
            @mains_created = 0
            @mains_ahead = 0
          else
            @mains_ahead += 1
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
          Gate.new(in_force: true, now: @now, last_side_at: doubt, last_side: :attempt, mains_created: created.count { |at, standing| standing.main? && at > doubt })
        elsif last
          Gate.new(in_force: true, now: @now, last_side_at: created[last].first, last_side: :created,
                   mains_created: created.drop(last + 1).count { |_at, standing| standing.main? })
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
      # what came of it: the product may be in the shop. An attempt whose
      # product the import created counts with the created ones; one whose
      # product a person linked afterwards (a product "the shop had") is in
      # the shop since the attempt, and counts here.
      def doubtful_side_since(from)
        ScheduledDraft.open.or(ScheduledDraft.doubtful).where("scheduled_drafts.started_at > ?", from)
                      .where.not(prepared_product_id: ShopProduct.where(origin: "created").select(:prepared_product_id)).includes(prepared_product: :franchise)
                      .select { |attempt| Imports::Standing.of(attempt.prepared_product).side? }.map(&:started_at).max
      end
    end
  end
end
