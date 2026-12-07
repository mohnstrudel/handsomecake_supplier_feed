module Pricing
  # The reference rate prices are calculated with: the latest one the ECB
  # published, stored with its day and source. A rate is never estimated: if
  # none is recent enough, nothing is priced.
  module ExchangeRates
    BASE = EcbFeed::BASE
    QUOTE = Rules::BASIS_CURRENCY
    # The file changes once per working day; asking more often gains nothing.
    REFRESH_AFTER = 6.hours

    module_function

    # Reads the ECB's file and stores its rate. Reading the same day again
    # only notes that it was read.
    def refresh!(feed: EcbFeed.new, now: Time.current)
      rate = feed.fetch(QUOTE)
      record = ExchangeRate.find_or_initialize_by(source: EcbFeed::SOURCE, base_currency: BASE, quote_currency: QUOTE, rate_date: rate.date)
      if record.persisted? && record.rate != rate.rate
        EventLog.warn("pricing.rate_revised", date: rate.date.iso8601, previous: record.rate.to_s, current: rate.rate.to_s)
      end
      record.update!(rate: rate.rate, fetched_at: now)
      EventLog.info("pricing.rate", date: rate.date.iso8601, usd_per_eur: rate.rate.to_s)
      record
    rescue ActiveRecord::RecordNotUnique
      retry
    end

    # The latest stored rate, or nil when it is older than the allowed age.
    def current(today: Date.current, max_age_days: FeedSettings.exchange_rate_max_age_days)
      latest = ExchangeRate.latest(base: BASE, quote: QUOTE)
      latest if latest && latest.rate_date >= today - max_age_days
    end

    # The rate to calculate with. Asks the ECB first when the stored rate was
    # last read some time ago; a failure of that request is not a failure of
    # the calculation as long as a recent rate is at hand.
    def current!(feed: nil, now: Time.current)
      latest = ExchangeRate.latest(base: BASE, quote: QUOTE)
      if latest.nil? || latest.fetched_at < now - REFRESH_AFTER
        begin
          refresh!(feed: feed || EcbFeed.new, now: now)
        rescue Http::Error, RateFeedError => e
          EventLog.warn("pricing.rate_unavailable", error: e.class.name, message: e.message.to_s.truncate(200))
        end
      end

      current(today: now.to_date) or raise NoRateError, "No ECB reference rate of the last #{FeedSettings.exchange_rate_max_age_days} days is stored."
    end
  end
end
