module Admin
  # What the scheduled run set out to write on today's business day, against
  # the limits of the day (#111): drafts, activations, stock, prices. The dashboard
  # and the page of the scheduled runs read it, so that the two count one
  # way. From the attempts' rows and the settings alone; it decides nothing:
  # the writers check their limits themselves.
  class AutomationNumbers
    # used: attempts of today, whatever came of them, as the limit counts
    # them; limit: the day's; released: whether the stage or the switch in
    # force has the run write this at all.
    Limit = Data.define(:kind, :used, :limit, :released) do
      def released? = released
      def used_up? = used >= limit
    end

    # now: the time the business day is taken from.
    def initialize(now: Time.current)
      @now = now
    end

    def limits = [ drafts, activations, stock, prices ]

    def drafts
      @drafts ||= Limit.new(kind: :drafts, used: ScheduledDraft.today(@now).count, limit: FeedSettings.import_automation_drafts_per_day,
                            released: FeedSettings.import_automation_creates_drafts?)
    end

    def activations
      @activations ||= Limit.new(kind: :activations, used: ScheduledActivation.today(@now).count, limit: FeedSettings.import_automation_activations_per_day,
                                 released: FeedSettings.import_automation_activates?)
    end

    # The day's limit counts no product whose stock was only cut to 0
    # (ScheduledMaintenance.counted, decision A of #30).
    def stock
      @stock ||= Limit.new(kind: :stock, used: stock_attempts.counted.count, limit: FeedSettings.import_automation_stock_per_day,
                           released: FeedSettings.import_automation_keeps_stock?)
    end

    # Every stock write of today, the cuts to 0 among them, and not those
    # that wrote the warehouse location alone (#168).
    def stock_attempts = ScheduledMaintenance.today(@now).of_stock

    # The prices have the stock's limit, counted apart, without the products
    # of which a discount ended (#30, part 2).
    def prices
      @prices ||= Limit.new(kind: :prices, used: price_attempts.prices_counted.count, limit: FeedSettings.import_automation_stock_per_day,
                            released: FeedSettings.import_automation_keeps_prices?)
    end

    # Every write of the prices of today, the ends of discounts among them.
    def price_attempts = ScheduledMaintenance.today(@now).of_prices

    # Too many stock writes of the day were left in doubt: the run writes no
    # further stock on it, a cut to 0 neither (Imports::Automation::Maintenances).
    def stock_ended?
      return @stock_ended if defined?(@stock_ended)

      @stock_ended = ScheduledMaintenance.doubts_on(FeedSettings.business_day(@now)) >= Imports::Automation::Maintenances::DOUBTS_A_DAY
    end
  end
end
