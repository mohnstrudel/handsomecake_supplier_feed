require "rails_helper"

RSpec.describe Http::UrlGuard do
  subject(:guard) { described_class.new(allowed_hosts: [ "supplier.example.com", "cdn.example.com" ]) }

  let(:public_address) { NetworkStubs::PUBLIC_ADDRESS }

  def resolving_to(*addresses)
    described_class.new(allowed_hosts: [ "supplier.example.com" ], resolver: ->(_host) { addresses })
  end

  def rejection(url, guard_under_test = guard)
    guard_under_test.validate!(url)
    nil
  rescue Http::UnsafeUrlError => e
    e
  end

  describe "#validate!" do
    context "with an allow-listed https URL" do
      it "returns the parsed URI and the address the connection must be pinned to" do
        target = guard.validate!("https://supplier.example.com/shop-all/?sort=newest")

        expect(target).to be_a(described_class::Target)
        expect(target.uri).to eq(URI("https://supplier.example.com/shop-all/?sort=newest"))
        expect(target.address).to eq(public_address)
      end

      it "accepts every host on the allow-list" do
        expect(guard.validate!("https://cdn.example.com/images/1.jpg").uri.host).to eq("cdn.example.com")
      end

      it "compares hosts case-insensitively" do
        expect(guard.validate!("https://SUPPLIER.Example.com/a").address).to eq(public_address)
        expect(described_class.new(allowed_hosts: [ "Supplier.EXAMPLE.com" ]).validate!("https://supplier.example.com/").address).to eq(public_address)
      end

      it "accepts the explicit default port" do
        expect(guard.validate!("https://supplier.example.com:443/a").uri.port).to eq(443)
      end

      it "ignores surrounding whitespace" do
        expect(guard.validate!("  https://supplier.example.com/a  ").uri.path).to eq("/a")
      end

      it "resolves the host with the injected resolver and pins the first address" do
        asked = []
        resolver = lambda do |host|
          asked << host
          [ "93.184.216.34", "2606:2800:220:1:248:1893:25c8:1946" ]
        end
        target = described_class.new(allowed_hosts: [ "supplier.example.com" ], resolver: resolver).validate!("https://supplier.example.com/")

        expect(asked).to eq([ "supplier.example.com" ])
        expect(target.address).to eq("93.184.216.34")
      end

      it "accepts a host that resolves to a public IPv6 address" do
        expect(resolving_to("2606:2800:220:1:248:1893:25c8:1946").validate!("https://supplier.example.com/").address)
          .to eq("2606:2800:220:1:248:1893:25c8:1946")
      end
    end

    context "with a scheme other than https" do
      it "rejects http by default" do
        error = rejection("http://supplier.example.com/")

        expect(error).to be_a(Http::UnsafeUrlError)
        expect(error.message).to include("scheme \"http\" is not allowed")
        expect(error.url).to eq("http://supplier.example.com/")
      end

      it "accepts http only when explicitly allowed" do
        permissive = described_class.new(allowed_hosts: [ "supplier.example.com" ], allow_http: true)

        expect(permissive.validate!("http://supplier.example.com/a").address).to eq(public_address)
        expect(permissive.validate!("https://supplier.example.com/a").address).to eq(public_address)
      end

      it "rejects every non-http scheme even when http is allowed" do
        permissive = described_class.new(allowed_hosts: [ "supplier.example.com" ], allow_http: true)

        [ "ftp://supplier.example.com/", "file:///etc/passwd", "gopher://supplier.example.com/", "javascript:alert(1)" ].each do |url|
          expect { permissive.validate!(url) }.to raise_error(Http::UnsafeUrlError, /not an absolute http\(s\) URL/)
        end
      end
    end

    context "with a host that is not on the allow-list" do
      it "rejects it" do
        expect { guard.validate!("https://evil.com/") }.to raise_error(Http::UnsafeUrlError, /host evil\.com is not on the allow-list/)
      end

      it "rejects subdomains and look-alike hosts" do
        [ "https://sub.supplier.example.com/", "https://supplier.example.com.evil.com/", "https://evilsupplier.example.com/", "https://example.com/" ].each do |url|
          expect { guard.validate!(url) }.to raise_error(Http::UnsafeUrlError, /not on the allow-list/)
        end
      end

      it "rejects localhost" do
        expect { guard.validate!("https://localhost/") }.to raise_error(Http::UnsafeUrlError, /not on the allow-list/)
      end

      it "is not fooled by the allowed host appearing in the path, query or fragment" do
        [ "https://evil.com/supplier.example.com", "https://evil.com/?next=supplier.example.com", "https://evil.com/\#@supplier.example.com/" ].each do |url|
          expect { guard.validate!(url) }.to raise_error(Http::UnsafeUrlError, /host evil\.com is not on the allow-list/)
        end
      end

      it "does not resolve the host at all" do
        resolver = ->(_host) { raise "resolver must not be called" }
        guard = described_class.new(allowed_hosts: [ "supplier.example.com" ], resolver: resolver)

        expect { guard.validate!("https://evil.com/") }.to raise_error(Http::UnsafeUrlError)
      end

      it "rejects everything when the allow-list is empty" do
        expect { described_class.new(allowed_hosts: []).validate!("https://supplier.example.com/") }.to raise_error(Http::UnsafeUrlError)
      end
    end

    context "with an IP address literal" do
      [
        "https://127.0.0.1/", "https://10.0.0.5/admin", "https://169.254.169.254/latest/meta-data/", "https://93.184.216.34/",
        "https://[::1]/", "https://[fc00::1]/", "https://[::ffff:127.0.0.1]/", "https://[2606:2800:220:1:248:1893:25c8:1946]/",
        "https://2130706433/", "https://0x7f000001/", "https://017700000001/", "https://0/"
      ].each do |url|
        it "rejects #{url}" do
          expect { guard.validate!(url) }.to raise_error(Http::UnsafeUrlError, /IP address literals are not allowed/)
        end
      end

      it "rejects IP literals even when they were put on the allow-list" do
        guard = described_class.new(allowed_hosts: [ "127.0.0.1", "93.184.216.34", "[::1]", "2130706433" ])

        [ "https://127.0.0.1/", "https://93.184.216.34/", "https://[::1]/", "https://2130706433/" ].each do |url|
          expect { guard.validate!(url) }.to raise_error(Http::UnsafeUrlError, /IP address literals are not allowed/)
        end
      end

      it "rejects shortened and octal dotted forms" do
        [ "https://127.1/", "https://0177.0.0.1/", "https://0x7f.0x0.0x0.0x1/" ].each do |url|
          expect { guard.validate!(url) }.to raise_error(Http::UnsafeUrlError)
        end
      end
    end

    context "with credentials in the URL" do
      it "rejects an allowed host used as the user name of another host" do
        error = rejection("https://supplier.example.com@evil.com/")

        expect(error).to be_a(Http::UnsafeUrlError)
        expect(error.message).to include("credentials in URLs are not allowed")
      end

      it "rejects credentials for an allowed host" do
        expect { guard.validate!("https://user:secret@supplier.example.com/") }.to raise_error(Http::UnsafeUrlError, /credentials/)
        expect { guard.validate!("https://user@supplier.example.com/") }.to raise_error(Http::UnsafeUrlError, /credentials/)
      end

      it "rejects the backslash variant of the trick" do
        expect { guard.validate!("https://supplier.example.com\\@evil.com/") }.to raise_error(Http::UnsafeUrlError)
      end
    end

    context "with a non-default port" do
      it "rejects other ports on an allowed host" do
        expect { guard.validate!("https://supplier.example.com:8443/") }.to raise_error(Http::UnsafeUrlError, /non-default port 8443/)
        expect { guard.validate!("https://supplier.example.com:80/") }.to raise_error(Http::UnsafeUrlError, /non-default port 80/)
        expect { guard.validate!("https://supplier.example.com:22/") }.to raise_error(Http::UnsafeUrlError, /non-default port 22/)
      end

      it "requires the scheme's own default port when http is allowed" do
        permissive = described_class.new(allowed_hosts: [ "supplier.example.com" ], allow_http: true)

        expect { permissive.validate!("http://supplier.example.com:8080/") }.to raise_error(Http::UnsafeUrlError, /non-default port 8080/)
        expect { permissive.validate!("http://supplier.example.com:443/") }.to raise_error(Http::UnsafeUrlError, /non-default port 443/)
      end
    end

    context "when the host resolves to a non-public address" do
      {
        "private 10.0.0.0/8" => "10.0.0.5",
        "private 172.16.0.0/12" => "172.16.0.1",
        "private 192.168.0.0/16" => "192.168.1.10",
        "loopback" => "127.0.0.1",
        "the cloud metadata service" => "169.254.169.254",
        "link-local" => "169.254.10.20",
        "carrier-grade NAT" => "100.64.0.1",
        "the unspecified address" => "0.0.0.0",
        "IPv6 loopback" => "::1",
        "IPv6 unique-local fc00::/7 (fc)" => "fc00::1",
        "IPv6 unique-local fc00::/7 (fd)" => "fd12:3456:789a::1",
        "IPv6 link-local" => "fe80::1",
        "IPv4-mapped loopback" => "::ffff:127.0.0.1",
        "IPv4-mapped private" => "::ffff:10.0.0.5",
        "NAT64 of a private address" => "64:ff9b::a00:5"
      }.each do |label, address|
        it "rejects #{label} (#{address})" do
          expect { resolving_to(address).validate!("https://supplier.example.com/") }
            .to raise_error(Http::UnsafeUrlError, /resolves to a non-public address/)
        end
      end

      it "rejects a mix of public and private addresses, whatever their order" do
        expect { resolving_to("93.184.216.34", "10.0.0.5").validate!("https://supplier.example.com/") }
          .to raise_error(Http::UnsafeUrlError, /resolves to a non-public address/)
        expect { resolving_to("127.0.0.1", "93.184.216.34").validate!("https://supplier.example.com/") }
          .to raise_error(Http::UnsafeUrlError, /resolves to a non-public address/)
        expect { resolving_to("93.184.216.34", "::1").validate!("https://supplier.example.com/") }
          .to raise_error(Http::UnsafeUrlError, /resolves to a non-public address/)
      end

      it "rejects an answer that is not an IP address" do
        expect { resolving_to("not-an-address").validate!("https://supplier.example.com/") }
          .to raise_error(Http::UnsafeUrlError, /resolves to a non-public address/)
      end
    end

    context "when the host does not resolve" do
      it "rejects an empty answer" do
        expect { resolving_to.validate!("https://supplier.example.com/") }.to raise_error(Http::UnsafeUrlError, /did not resolve/)
      end

      it "rejects a nil answer" do
        guard = described_class.new(allowed_hosts: [ "supplier.example.com" ], resolver: ->(_host) { nil })

        expect { guard.validate!("https://supplier.example.com/") }.to raise_error(Http::UnsafeUrlError, /did not resolve/)
      end
    end

    context "with a malformed or incomplete URL" do
      [ "https://supplier.example.com/a b", "http://[bad", "https://supplier.example.com\n/x" ].each do |url|
        it "rejects #{url.inspect} as malformed" do
          expect { guard.validate!(url) }.to raise_error(Http::UnsafeUrlError, /malformed URL/)
        end
      end

      [ "/relative/path", "//supplier.example.com/x", "supplier.example.com/x", "mailto:someone@supplier.example.com", "", nil ].each do |url|
        it "rejects #{url.inspect} as not absolute" do
          expect { guard.validate!(url) }.to raise_error(Http::UnsafeUrlError, /not an absolute http\(s\) URL/)
        end
      end

      [ "https://", "https:///path", "https:supplier.example.com" ].each do |url|
        it "rejects #{url.inspect} because the host is missing" do
          expect { guard.validate!(url) }.to raise_error(Http::UnsafeUrlError, /host is missing/)
        end
      end
    end

    it "raises an error that carries the offending URL" do
      error = rejection("https://evil.com/steal")

      expect(error.url).to eq("https://evil.com/steal")
      expect(error.message).to start_with("Refusing to request https://evil.com/steal")
      expect(error).to be_a(Http::Error)
    end
  end

  describe "#allowed?" do
    it "is true for a URL that passes validation" do
      expect(guard.allowed?("https://supplier.example.com/a")).to be(true)
    end

    it "is false instead of raising for a URL that fails validation" do
      expect(guard.allowed?("https://evil.com/")).to be(false)
      expect(guard.allowed?("http://supplier.example.com/")).to be(false)
      expect(guard.allowed?("https://127.0.0.1/")).to be(false)
      expect(guard.allowed?("not a url")).to be(false)
      expect(resolving_to("10.0.0.5").allowed?("https://supplier.example.com/")).to be(false)
    end
  end

  describe ".public_address?" do
    it "is true for publicly routable addresses" do
      [ "93.184.216.34", "8.8.8.8", "172.32.0.1", "2606:2800:220:1:248:1893:25c8:1946", "::ffff:93.184.216.34" ].each do |address|
        expect(described_class.public_address?(address)).to be(true), "expected #{address} to be public"
      end
    end

    it "is false for private, loopback, link-local, metadata and reserved addresses" do
      [
        "10.0.0.1", "10.255.255.255", "172.16.0.1", "172.31.255.255", "192.168.1.1", "127.0.0.1", "127.255.255.254",
        "169.254.169.254", "100.64.0.1", "0.0.0.0", "192.0.2.1", "198.51.100.1", "203.0.113.1", "198.18.0.1",
        "224.0.0.1", "255.255.255.255", "::", "::1", "fc00::1", "fdff:ffff::1", "fe80::1", "ff02::1", "2001:db8::1",
        "::ffff:10.0.0.1", "::ffff:169.254.169.254"
      ].each do |address|
        expect(described_class.public_address?(address)).to be(false), "expected #{address} to be non-public"
      end
    end

    it "accepts IPAddr instances" do
      expect(described_class.public_address?(IPAddr.new("8.8.8.8"))).to be(true)
      expect(described_class.public_address?(IPAddr.new("10.1.2.3"))).to be(false)
    end

    it "is false for anything that is not an IP address" do
      expect(described_class.public_address?("not-an-ip")).to be(false)
      expect(described_class.public_address?("")).to be(false)
      expect(described_class.public_address?(nil)).to be(false)
    end
  end

  describe ".default_resolver" do
    it "is replaced in the test environment so that specs never touch DNS" do
      expect(described_class.default_resolver.call("anything.invalid")).to eq([ NetworkStubs::PUBLIC_ADDRESS ])
    end
  end
end
