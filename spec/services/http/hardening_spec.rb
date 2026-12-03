require "rails_helper"

# Ways around the outbound-request safeguards that were found by review and
# closed. Every example here describes a request that must not get through, or
# a rule that must not be skipped.
RSpec.describe "Outbound HTTP hardening" do
  let(:token) { "HandsomeCakeSupplierFeed" }

  describe Http::RobotsTxt do
    def robots(body)
      described_class.parse(body)
    end

    it "reads the first group of a file that starts with a byte order mark" do
      rules = robots("﻿User-agent: *\nDisallow: /private/\n")

      expect(rules.matched_agent(token)).to eq("*")
      expect(rules.allowed?("/private/page", token)).to be(false)
    end

    it "reads a file delivered as raw bytes" do
      rules = robots("\xEF\xBB\xBFUser-agent: *\nDisallow: /\n".b)

      expect(rules.allowed?("/anything", token)).to be(false)
    end

    it "matches the product token as a whole, not as a substring" do
      rules = robots(<<~ROBOTS)
        User-agent: *
        Disallow: /private/

        User-agent: Feed
        Disallow:
      ROBOTS

      expect(rules.matched_agent(token)).to eq("*")
      expect(rules.allowed?("/private/page", token)).to be(false)
    end

    it "compares percent-encoded unreserved characters decoded" do
      rules = robots("User-agent: *\nDisallow: /private/\n")

      expect(rules.allowed?("/%70rivate/page", token)).to be(false)
      expect(rules.allowed?("/%50rivate/page", token)).to be(true)
    end

    it "keeps an encoded reserved character distinct from the literal one" do
      rules = robots("User-agent: *\nDisallow: /a%2fb\n")

      expect(rules.allowed?("/a%2Fb", token)).to be(false)
      expect(rules.allowed?("/a/b", token)).to be(true)
    end
  end

  describe Http::RobotsPolicy do
    let(:base) { "https://supplier.example.com" }
    let(:supplier) { create(:supplier, base_url: base, configuration: { "robots_policy" => "enforce" }) }
    let(:responses) { [] }
    let(:fetched) { [] }
    let(:fetcher) do
      lambda do |url|
        fetched << url
        responses.shift || [ 200, "User-agent: *\nDisallow: /private/\n" ]
      end
    end

    def policy
      described_class.new(Supplier.find(supplier.id), fetcher: fetcher)
    end

    def uri(path)
      URI("#{base}#{path}")
    end

    [ 401, 403, 451 ].each do |status|
      it "treats HTTP #{status} for robots.txt as a refusal, not as permission" do
        responses << [ status, "" ]

        expect { policy.check!(uri("/products/1")) }.to raise_error(Http::RobotsDisallowedError)
      end
    end

    it "treats a missing robots.txt as no restrictions" do
      responses << [ 404, "" ]

      expect(policy.check!(uri("/products/1"))).to be_nil
    end

    it "asks again soon after robots.txt could not be fetched" do
      responses << [ 599, "" ]
      expect { policy.check!(uri("/products/1")) }.to raise_error(Http::RobotsDisallowedError)

      travel 10.minutes
      expect { policy.check!(uri("/products/1")) }.to raise_error(Http::RobotsDisallowedError)
      expect(fetched.size).to eq(1)

      travel 6.minutes
      expect(policy.check!(uri("/products/1"))).to be_nil
      expect(fetched.size).to eq(2)
    end

    it "keeps a successfully fetched robots.txt for the whole cache lifetime" do
      policy.check!(uri("/products/1"))
      travel 16.minutes
      policy.check!(uri("/products/1"))

      expect(fetched.size).to eq(1)
    end
  end

  describe Http::UrlGuard do
    def resolving_to(*addresses)
      described_class.new(allowed_hosts: [ "supplier.example.com" ], resolver: ->(_host) { addresses })
    end

    {
      "an IPv4-compatible loopback address" => "::127.0.0.1",
      "an IPv4-compatible private address" => "::10.0.0.5",
      "a 6to4 address wrapping a loopback address" => "2002:7f00:1::1",
      "a 6to4 address wrapping a private address" => "2002:a00:5::1",
      "a Teredo address" => "2001:0:4136:e378:8000:63bf:3fff:fdd2",
      "the local-use NAT64 prefix" => "64:ff9b:1::a00:5"
    }.each do |label, address|
      it "rejects a host that resolves to #{label} (#{address})" do
        expect { resolving_to(address).validate!("https://supplier.example.com/") }
          .to raise_error(Http::UnsafeUrlError, /resolves to a non-public address/)
      end
    end

    it "still accepts an ordinary public IPv6 address" do
      target = resolving_to("2606:2800:220:1:248:1893:25c8:1946").validate!("https://supplier.example.com/")

      expect(target.address).to eq("2606:2800:220:1:248:1893:25c8:1946")
    end

    it "hands on the host without its trailing dot" do
      target = resolving_to(NetworkStubs::PUBLIC_ADDRESS).validate!("https://supplier.example.com./shop-all/?sort=newest")

      expect(target.uri.to_s).to eq("https://supplier.example.com/shop-all/?sort=newest")
    end
  end
end
