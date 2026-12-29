module Admin
  # What happens next with a prepared product that is not in the shop (#158),
  # for the column "Shop" of the lists and the head of its page: where its
  # preparation stands, and for a ready one whether the scheduled run goes on
  # by itself ("planned") or it waits for a person. It is a lookup for the
  # rows of a page and the filter that lists them, from one object, so that a
  # row's word and the filter cannot disagree. It reads the database alone,
  # and nothing in a run or a writer asks it.
  #
  #   outlook = Admin::ShopOutlook.new          # one a request: it keeps the walk
  #   outlook.for(entries)                      # { prepared product ID => Outlook }, entries: Admin::ShopLinks::Entry
  #   outlook.prepared(scope, "planned")        # the prepared products of a scope with that word
  #   outlook.planned_ids                       # the IDs of the ready products that are planned (Admin::ShopStates)
  #
  # The verdict on a ready product is Imports::Automation::DraftCheck's and is
  # not worked out a second way here. "Planned" stands only where the run
  # would create the product, or what holds it ends without a person
  # (DraftCheck.by_itself?), and never while the run creates no products at
  # all (DraftCheck.resting).
  class ShopOutlook
    # kind: the word (KINDS). code: why, as DraftCheck names it for a ready
    # product, or the first reason an excluded one has. why: a ready
    # product's in a few words, or nil where there is nothing to add; an
    # exclusion's words are the page's (Admin::ShopLinksHelper#shop_why).
    Outlook = Data.define(:kind, :code, :why) do
      def initialize(kind:, code: nil, why: nil) = super

      def waits? = kind == "waits"
    end
    KINDS = %w[joined excluded paused failed preparing review planned waits].freeze
    # The kinds a list can be narrowed to, those of a ready product.
    FILTERS = %w[planned waits].freeze
    # Where the preparation stands (PreparedProduct::STATES), but for "ready".
    STATES = { "new" => "preparing", "waiting" => "preparing", "failed" => "failed", "review" => "review" }.freeze

    # now: a time. check: what answers for the ready products (DraftCheck).
    def initialize(now: Time.current, check: Imports::Automation::DraftCheck.new(now: now))
      @check = check
    end

    # What a list says of these entries of Admin::ShopLinks: of those that
    # are prepared and not in the shop. One that is neither has none, nor has
    # one the shop no longer has (Entry#gone?: that is the word then), nor has
    # a product with a hold that says nothing about its preparation
    # (stock_only). The number of queries does not grow with the entries; the
    # line is walked only where one of them is in it.
    def for(entries)
      ready, others = entries.select { |entry| entry.prepared? && !entry.in_shop? && !entry.gone? }.partition { |entry| entry.state == "ready" && entry.hold.nil? }
      others.to_h { |entry| [ entry.prepared_product_id, unready(entry) ] }.compact.merge(ready_ones(ready.map(&:prepared_product_id).uniq))
    end

    # The prepared products of a scope with that word (FILTERS).
    def prepared(scope, filter)
      case filter
      when "planned" then scope.where(id: going)
      when "waits"
        scope.in_state("ready").where(hold: nil).where.not(id: ShopProduct.select(:prepared_product_id)).where.not(id: going)
      else raise ArgumentError, "unknown filter #{filter.inspect}"
      end
    end

    # The IDs of the products the run goes on with by itself, for the numbers
    # of the supplier catalog's tabs. Where the line was walked for the rows
    # of the page, or will be (rows: true), the walk says it. Otherwise the
    # check is asked for the IDs alone (DraftCheck#going_on), which are the
    # same and cost far less than the reasons.
    def planned_ids(rows: false)
      return [] if resting
      return going if rows || @line

      @going_on ||= @check.going_on
    end

    private

    def going
      @going ||= resting ? [] : line.filter_map { |id, found| id if Imports::Automation::DraftCheck.by_itself?(found) }
    end

    # The walk over the line of ready products, once.
    def line = @line ||= @check.line_verdicts.to_h

    # Why the run creates no product at all now, or nil; asked once.
    def resting
      return @resting if defined?(@resting)

      @resting = Imports::Automation::DraftCheck.resting
    end

    def unready(entry)
      if entry.hold == "joined" then Outlook.new(kind: "joined")
      elsif entry.excluded? then Outlook.new(kind: "excluded", code: entry.exclusion)
      elsif entry.hold == "paused" then Outlook.new(kind: "paused")
      elsif entry.hold.nil? then STATES[entry.state]&.then { |kind| Outlook.new(kind: kind) }
      end
    end

    def ready_ones(ids)
      return {} if ids.empty?
      return ids.index_with { waits(resting, "Scheduled run: #{Imports::Automation::DraftCheck::RESTING.fetch(resting)}") } if resting

      in_line = @check.line_among(ids)
      apart = @check.apart(ids - in_line)
      ids.index_with { |id| in_line.include?(id) ? in_the_line(id) : waits(apart[id], Imports::Automation::DraftCheck::APART[apart[id]]) }
    end

    # A product that left the line since it was asked for waits, without a
    # reason: the next look at the page says how it stands.
    def in_the_line(id)
      return waits(nil, nil) unless line.key?(id)

      found = line[id]
      why = (found.named || Imports::Automation::DraftCheck::LABELS[found.code]) if found
      going.include?(id) ? Outlook.new(kind: "planned", code: found&.code, why: why) : waits(found.code, why)
    end

    def waits(code, why) = Outlook.new(kind: "waits", code: code, why: why)
  end
end
