require "rails_helper"

RSpec.describe Pricing::ExchangeRates do
  let(:url) { Pricing::EcbFeed::URL }
  let(:file) { Rails.root.join("spec/fixtures/ecb/eurofxref-daily.xml").read }

  def ecb_file(date:, usd:)
    <<~XML
      <?xml version="1.0" encoding="UTF-8"?>
      <gesmes:Envelope xmlns:gesmes="http://www.gesmes.org/xml/2002-08-01" xmlns="http://www.ecb.int/vocabulary/2002-08-01/eurofxref">
        <Cube><Cube time='#{date}'><Cube currency='USD' rate='#{usd}'/><Cube currency='JPY' rate='174.31'/></Cube></Cube>
      </gesmes:Envelope>
    XML
  end

  describe Pricing::EcbFeed do
    it "reads day and rate from the ECB's file" do
      stub_request(:get, url).to_return(status: 200, body: file, headers: { "Content-Type" => "text/xml" })

      rate = described_class.new.fetch("USD")

      expect(rate.rate).to eq(BigDecimal("1.0865"))
      expect(rate.rate).to be_a(BigDecimal)
      expect(rate.date).to eq(Date.new(2026, 12, 7))
    end

    it "asks no host but the ECB's" do
      expect { Http::Client.for_service(hosts: [ described_class::HOST ]).get("https://example.com/eurofxref-daily.xml") }.to raise_error(Http::UnsafeUrlError)
    end

    it "refuses a file without the currency, without a day, or with something that is not a number" do
      feed = described_class.new

      expect { feed.parse(ecb_file(date: "2026-12-07", usd: "1.0865"), "GBP") }.to raise_error(Pricing::RateFeedError, /no GBP rate/)
      expect { feed.parse("<Envelope><Cube/></Envelope>", "USD") }.to raise_error(Pricing::RateFeedError, /no day/)
      expect { feed.parse(ecb_file(date: "2026-12-07", usd: "1,0865"), "USD") }.to raise_error(Pricing::RateFeedError, /no USD rate/)
      expect { feed.parse(ecb_file(date: "2026-12-07", usd: "-1.08"), "USD") }.to raise_error(Pricing::RateFeedError, /no USD rate/)
      expect { feed.parse(ecb_file(date: "yesterday", usd: "1.0865"), "USD") }.to raise_error(Pricing::RateFeedError, /could not be read/)
      expect { feed.parse("not xml at all <", "USD") }.to raise_error(Pricing::RateFeedError)
    end

    it "refuses a value that cannot be a euro rate of the dollar" do
      feed = described_class.new

      expect { feed.parse(ecb_file(date: "2026-12-07", usd: "174.31"), "USD") }.to raise_error(Pricing::RateFeedError, /cannot be right/)
      expect { feed.parse(ecb_file(date: "2026-12-07", usd: "0.01"), "USD") }.to raise_error(Pricing::RateFeedError, /cannot be right/)
    end
  end

  describe ".refresh!" do
    it "stores rate, day and source" do
      stub_request(:get, url).to_return(status: 200, body: file)

      record = travel_to(Time.utc(2026, 12, 7, 18)) { described_class.refresh! }

      expect(record).to have_attributes(base_currency: "EUR", quote_currency: "USD", rate: BigDecimal("1.0865"), rate_date: Date.new(2026, 12, 7), source: "ecb")
      expect(record.fetched_at).to eq(Time.utc(2026, 12, 7, 18))
    end

    it "keeps one row per day, however often the file is read" do
      stub_request(:get, url).to_return(status: 200, body: file)

      travel_to(Time.utc(2026, 12, 7, 18)) { described_class.refresh! }
      travel_to(Time.utc(2026, 12, 8, 9)) { described_class.refresh! }

      expect(ExchangeRate.count).to eq(1)
      expect(ExchangeRate.sole.fetched_at).to eq(Time.utc(2026, 12, 8, 9))
    end

    it "adds a row for a new day and keeps the old one" do
      stub_request(:get, url).to_return({ status: 200, body: file }, { status: 200, body: ecb_file(date: "2026-12-08", usd: "1.0901") })

      described_class.refresh!
      described_class.refresh!

      expect(ExchangeRate.order(:rate_date).pluck(:rate_date, :rate)).to eq([ [ Date.new(2026, 12, 7), BigDecimal("1.0865") ], [ Date.new(2026, 12, 8), BigDecimal("1.0901") ] ])
    end

    it "stores nothing when the file cannot be read" do
      stub_request(:get, url).to_return(status: 200, body: "<html>maintenance</html>")

      expect { described_class.refresh! }.to raise_error(Pricing::RateFeedError)
      expect(ExchangeRate.count).to eq(0)
    end
  end

  describe ".current" do
    it "is the latest stored rate" do
      create(:exchange_rate, rate_date: Date.new(2026, 12, 4), rate: "1.0800")
      create(:exchange_rate, rate_date: Date.new(2026, 12, 7), rate: "1.0865")

      expect(described_class.current(today: Date.new(2026, 12, 8)).rate).to eq(BigDecimal("1.0865"))
    end

    it "bridges a weekend and holidays" do
      create(:exchange_rate, rate_date: Date.new(2026, 12, 24))

      expect(described_class.current(today: Date.new(2026, 12, 28))).to be_present
    end

    it "is nil when the latest rate is too old: a rate is never assumed" do
      create(:exchange_rate, rate_date: Date.new(2026, 11, 20))

      expect(described_class.current(today: Date.new(2026, 12, 8))).to be_nil
      with_env("EXCHANGE_RATE_MAX_AGE_DAYS" => "30") { expect(described_class.current(today: Date.new(2026, 12, 8))).to be_present }
    end
  end

  describe ".current!" do
    it "reads the ECB's file when nothing is stored" do
      stub_request(:get, url).to_return(status: 200, body: file)

      rate = travel_to(Time.utc(2026, 12, 7, 18)) { described_class.current! }

      expect(rate.rate).to eq(BigDecimal("1.0865"))
      expect(a_request(:get, url)).to have_been_made.once
    end

    it "does not ask again within hours" do
      create(:exchange_rate, rate_date: Date.new(2026, 12, 7), fetched_at: Time.utc(2026, 12, 7, 17))

      travel_to(Time.utc(2026, 12, 7, 20)) { described_class.current! }

      expect(a_request(:get, url)).not_to have_been_made
    end

    it "asks again the next day" do
      create(:exchange_rate, rate_date: Date.new(2026, 12, 7), rate: "1.0865", fetched_at: Time.utc(2026, 12, 7, 17))
      stub_request(:get, url).to_return(status: 200, body: ecb_file(date: "2026-12-08", usd: "1.0901"))

      rate = travel_to(Time.utc(2026, 12, 8, 17)) { described_class.current! }

      expect(rate.rate).to eq(BigDecimal("1.0901"))
    end

    it "calculates with the stored rate when the ECB cannot be reached" do
      create(:exchange_rate, rate_date: Date.new(2026, 12, 7), rate: "1.0865", fetched_at: Time.utc(2026, 12, 7, 17))
      stub_request(:get, url).to_return(status: 503, body: "")

      rate = travel_to(Time.utc(2026, 12, 9, 9)) { described_class.current! }

      expect(rate.rate).to eq(BigDecimal("1.0865"))
    end

    it "raises when no recent rate can be had" do
      create(:exchange_rate, rate_date: Date.new(2026, 11, 2), fetched_at: Time.utc(2026, 11, 2, 17))
      stub_request(:get, url).to_return(status: 503, body: "")

      expect { travel_to(Time.utc(2026, 12, 9, 9)) { described_class.current! } }.to raise_error(Pricing::NoRateError, /No ECB reference rate/)
    end
  end
end
