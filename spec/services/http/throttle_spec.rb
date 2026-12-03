require "rails_helper"

RSpec.describe Http::Throttle do
  subject(:throttle) { described_class.new(sleeper: ->(seconds) { sleeps << seconds }, clock: -> { now }) }

  let(:start) { Time.zone.local(2026, 12, 1, 12, 0, 0) }
  let(:sleeps) { [] }
  let(:host) { "supplier.example.com" }

  # The injected clock; examples move it forward by assigning @now.
  def now = @now || start

  def advance(seconds)
    @now = now + seconds
  end

  describe "#wait!" do
    it "does not wait before the first request to a host" do
      expect(throttle.wait!(host, 5)).to eq(0.0)
      expect(sleeps).to be_empty
    end

    it "spaces consecutive requests to one host by the interval" do
      delays = Array.new(4) { throttle.wait!(host, 5) }

      expect(delays).to eq([ 0.0, 5.0, 10.0, 15.0 ])
      expect(sleeps).to eq([ 5.0, 10.0, 15.0 ])
    end

    it "sleeps for exactly the delay it returns" do
      throttle.wait!(host, 2.5)

      expect(throttle.wait!(host, 2.5)).to eq(2.5)
      expect(sleeps).to eq([ 2.5 ])
    end

    it "waits only for the remainder of the interval when time has passed" do
      throttle.wait!(host, 5)
      advance(3)

      expect(throttle.wait!(host, 5)).to eq(2.0)
      expect(sleeps).to eq([ 2.0 ])
    end

    it "does not wait once the interval has fully elapsed" do
      throttle.wait!(host, 5)
      advance(5)

      expect(throttle.wait!(host, 5)).to eq(0.0)

      advance(60)

      expect(throttle.wait!(host, 5)).to eq(0.0)
      expect(sleeps).to be_empty
    end

    it "keeps the full interval between requests when the caller really sleeps" do
      really_sleep = lambda do |seconds|
        sleeps << seconds
        advance(seconds)
      end
      sleeping = described_class.new(sleeper: really_sleep, clock: -> { now })

      request_times = Array.new(4) do
        sleeping.wait!(host, 5)
        now
      end

      expect(request_times.each_cons(2).map { |earlier, later| later - earlier }).to eq([ 5.0, 5.0, 5.0 ])
      expect(sleeps).to eq([ 5.0, 5.0, 5.0 ])
    end

    it "applies the interval of the current call to the next request" do
      throttle.wait!(host, 10)

      expect(throttle.wait!(host, 1)).to eq(10.0)
      expect(throttle.wait!(host, 1)).to eq(11.0)
    end

    it "throttles different hosts independently" do
      throttle.wait!(host, 5)

      expect(throttle.wait!("cdn.example.com", 5)).to eq(0.0)
      expect(throttle.wait!(host, 5)).to eq(5.0)
      expect(throttle.wait!("cdn.example.com", 0.5)).to eq(5.0)
      expect(sleeps).to eq([ 5.0, 5.0 ])
    end

    it "treats host names case-insensitively" do
      throttle.wait!("Supplier.Example.COM", 5)

      expect(throttle.wait!(host, 5)).to eq(5.0)
      expect(HttpThrottle.pluck(:host)).to eq([ host ])
    end

    it "does nothing for a zero interval" do
      expect(throttle.wait!(host, 0)).to eq(0.0)
      expect(throttle.wait!(host, 0)).to eq(0.0)
      expect(sleeps).to be_empty
      expect(HttpThrottle.count).to eq(0)
    end

    it "does nothing for a negative or missing interval" do
      expect(throttle.wait!(host, -1)).to eq(0.0)
      expect(throttle.wait!(host, nil)).to eq(0.0)
      expect(sleeps).to be_empty
      expect(HttpThrottle.count).to eq(0)
    end

    it "does not let a zero-interval request consume the host's reserved slot" do
      throttle.wait!(host, 5)
      throttle.wait!(host, 0)

      expect(throttle.wait!(host, 5)).to eq(5.0)
    end

    it "stores one row per host with the next free slot" do
      throttle.wait!(host, 5)
      throttle.wait!(host, 5)

      expect(HttpThrottle.count).to eq(1)
      expect(HttpThrottle.find_by!(host: host).next_request_at).to eq(start + 10)
    end

    it "shares the reservation between throttle instances, as separate processes would" do
      other = described_class.new(sleeper: ->(seconds) { sleeps << seconds }, clock: -> { now })
      throttle.wait!(host, 5)

      expect(other.wait!(host, 5)).to eq(5.0)
      expect(throttle.wait!(host, 5)).to eq(10.0)
    end
  end
end
