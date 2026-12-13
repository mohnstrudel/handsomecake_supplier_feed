module Daily
  # The jobs of a business day and the moment each is due from. Pure: from a
  # moment (or a day) and the settings, no query.
  #
  # Every time is local (BUSINESS_TIME_ZONE) and worked out for the day from
  # REPORT_TIME, never a time in UTC: 06:30 in Berlin is 05:30 UTC in winter
  # and 04:30 UTC in summer. A job is due from the report's time on the clock
  # less its minutes, on the same day: REPORT_TIME begins at
  # FeedSettings::REPORT_TIME_EARLIEST, which leaves room for the largest
  # MINUTES_BEFORE_REPORT. On the day the clock goes forward, a time in the
  # hour that does not exist is the same time an hour later; on the day it
  # goes back, a time in the hour that comes twice is the first of the two.
  class Schedule
    # The order a tick runs them in while the report is not due: the listings
    # behind the stock, the other known listings, the shop's stock, the
    # report.
    JOBS = %w[stock_listings listings shop_stock report].freeze
    # The jobs that read the supplier's listings.
    SUPPLIER_JOBS = %w[stock_listings listings].freeze
    # From how many minutes before the report each job is due (owner's open
    # decision 2 of #31): the listings three hours before, the shop's stock
    # one hour before.
    MINUTES_BEFORE_REPORT = { "stock_listings" => 180, "listings" => 180, "shop_stock" => 60, "report" => 0 }.freeze

    attr_reader :now, :day, :zone, :report_time

    def initialize(now: Time.current, day: nil, zone: FeedSettings.business_time_zone, report_time: FeedSettings.report_time)
      @now = now
      @zone = zone
      @report_time = report_time
      @day = day || now.in_time_zone(zone).to_date
    end

    def due_at(job)
      hours, minutes = report_time.split(":").map(&:to_i)
      at = (hours * 60) + minutes - MINUTES_BEFORE_REPORT.fetch(job)
      zone.local(day.year, day.month, day.day, at / 60, at % 60)
    end

    def due?(job) = due_at(job) <= now

    # The jobs due by now, in the order of JOBS.
    def due = JOBS.select { |job| due?(job) }
  end
end
