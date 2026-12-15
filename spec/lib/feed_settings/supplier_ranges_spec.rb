require "rails_helper"

# What the settings page may accept for the settings that decide how hard
# the app presses on a supplier (rule 7; #76, the plan's tables "The FNC
# behaviour" and "Synchronisation"). Written out here, not read from the
# registry or the docs, so that widening a range in the registry and
# writing the docs again still fails: a change of these numbers is the
# owner's decision.
RSpec.describe "The ranges of the supplier-facing settings" do
  # key => [default, lowest, highest] as the plan states them.
  def self.planned
    {
      "HTTP_MAX_RETRIES" => [ "3", "0", "3" ],
      "HTTP_RETRY_BASE_DELAY" => [ "2", "2", "60" ],
      "SYNC_MIN_REQUEST_INTERVAL" => [ "5", "5", "600" ],
      "ROBOTS_CACHE_TTL_SECONDS" => [ "86400", "300", "86400" ],
      "HTTP_MAX_BACKOFF" => [ "60", "10", "600" ],
      "HTTP_MAX_RETRY_AFTER" => [ "120", "0", "3600" ],
      "HTTP_OPEN_TIMEOUT" => [ "10", "1", "60" ],
      "HTTP_READ_TIMEOUT" => [ "30", "5", "120" ],
      "HTTP_MAX_RESPONSE_BYTES" => [ "5000000", "100000", "20000000" ],
      "HTTP_MAX_REDIRECTS" => [ "3", "0", "5" ],
      "SYNC_INITIAL_PAGES" => [ "1", "1", "5" ],
      "SYNC_MAX_PAGES" => [ "10", "1", "30" ],
      "SYNC_EXTRA_PAGES" => [ "1", "0", "5" ],
      "SYNC_BOUNDARY_RUN_LENGTH" => [ "3", "1", "20" ],
      "SYNC_DETAIL_LIMIT" => [ "60", "1", "200" ],
      "SYNC_MAX_RUNTIME_SECONDS" => [ "2400", "60", "3300" ],
      "REFRESH_BATCH_SIZE" => [ "15", "1", "100" ],
      "RETRY_BATCH_SIZE" => [ "20", "1", "100" ],
      "PRODUCT_MAX_FAILURES" => [ "5", "1", "50" ],
      "NOT_FOUND_THRESHOLD" => [ "3", "2", "20" ],
      "IMAGE_MAX_BYTES" => [ "25000000", "1000000", "50000000" ],
      "IMPORT_AUTOMATION_LIMIT" => [ "10", "1", "100" ],
      "STOCK_CHECK_BATCH_SIZE" => [ "40", "1", "500" ],
      "STOCK_REFILL_READING_MINUTES" => [ "30", "5", "1440" ],
      "STOCK_CHECK_AFTER_HOURS" => [ "24", "1", "336" ],
      "DAILY_MAX_RUNTIME_SECONDS" => [ "1500", "60", "3000" ]
    }
  end

  def cast(definition, value) = FeedSettings::Types.cast(definition, value)

  planned.each do |key, (default, lowest, highest)|
    it "accepts #{key} from #{lowest} to #{highest} (default #{default}) and nothing outside" do
      definition = FeedSettings::Registry[key]
      step = definition.type == :seconds ? BigDecimal("0.001") : 1
      number = ->(value) { FeedSettings::Types.format_number(value) }

      expect(definition.default).to eq(default)
      expect([ number.(definition.range.begin), number.(definition.range.end) ]).to eq([ lowest, highest ])
      expect(cast(definition, lowest)).to be_ok
      expect(cast(definition, highest)).to be_ok
      expect(cast(definition, number.(BigDecimal(highest) + step))).not_to be_ok
      expect(cast(definition, lowest == "0" ? "-1" : number.(BigDecimal(lowest) - step))).not_to be_ok
    end
  end

  it "lets the page make the app gentler towards a supplier, never more insistent than today's defaults" do
    range = ->(key) { FeedSettings::Registry[key].range }

    expect(range.("HTTP_MAX_RETRIES").end).to eq(3)
    expect(range.("HTTP_RETRY_BASE_DELAY").begin).to eq(2)
    expect(range.("SYNC_MIN_REQUEST_INTERVAL").begin).to eq(5)
    expect(range.("ROBOTS_CACHE_TTL_SECONDS").end).to eq(86_400)
    expect(range.("NOT_FOUND_THRESHOLD").begin).to be >= 2
  end

  it "pins every setting of the group that talks to suppliers" do
    supplier = FeedSettings::Registry.movable.select { |definition| definition.group == :supplier && definition.range }.map(&:key)

    expect(supplier - self.class.planned.keys).to eq([])
  end
end
