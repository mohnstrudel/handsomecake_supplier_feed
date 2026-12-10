module Pricing
  # The euro foreign exchange reference rates of the European Central Bank,
  # from its public daily file. The ECB publishes them on working days at
  # about 16:00 CET; the file states the day they are for.
  class EcbFeed
    HOST = "www.ecb.europa.eu".freeze
    URL = "https://#{HOST}/stats/eurofxref/eurofxref-daily.xml".freeze
    SOURCE = "ecb".freeze
    BASE = "EUR".freeze
    NUMBER = /\A\d{1,6}(\.\d{1,6})?\z/
    # A value outside these bounds is not a euro rate of that currency but a
    # misread file. The rate is then refused, never corrected.
    PLAUSIBLE = { "USD" => (BigDecimal("0.5")..BigDecimal("2.5")) }.freeze

    Rate = Data.define(:currency, :rate, :date)

    def initialize(http: nil)
      @http = http || Http::Client.for_service(hosts: [ HOST ], max_response_bytes: 200_000)
    end

    # The rate of one currency: how many of its units one euro buys.
    def fetch(currency)
      parse(@http.get(URL, headers: { "Accept" => "application/xml,text/xml" }).body, currency)
    end

    def parse(xml, currency)
      document = Nokogiri::XML(xml.to_s) { |config| config.strict.nonet }
      document.remove_namespaces!
      day = document.at_xpath("//Cube[@time]") or raise RateFeedError, "The ECB file states no day."
      value = day.at_xpath("Cube[@currency='#{currency}']")&.[]("rate").to_s
      raise RateFeedError, "The ECB file states no #{currency} rate." unless value.match?(NUMBER)

      rate = BigDecimal(value)
      bounds = PLAUSIBLE[currency]
      raise RateFeedError, "The ECB file states #{value} #{currency} per euro, which cannot be right." if bounds && !bounds.cover?(rate)

      Rate.new(currency: currency, rate: rate, date: Date.iso8601(day["time"].to_s))
    rescue Nokogiri::XML::SyntaxError, Date::Error => e
      raise RateFeedError, "The ECB file could not be read: #{e.message.to_s.truncate(120)}"
    end
  end
end
