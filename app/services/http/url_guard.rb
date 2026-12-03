require "ipaddr"
require "resolv"
require "uri"

module Http
  # Validates every outbound URL (including each redirect hop) before a
  # connection is opened:
  #
  # * https only (http can be allowed explicitly), default ports, no credentials
  # * host must be on the supplier's explicit allow-list
  # * the host must resolve exclusively to public addresses
  #
  # The validated address is returned so the client can pin the connection to
  # it, which closes the DNS-rebinding window between check and use.
  class UrlGuard
    Target = Data.define(:uri, :address)

    BLOCKED_RANGES = %w[
      0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12
      192.0.0.0/24 192.0.2.0/24 192.88.99.0/24 192.168.0.0/16 198.18.0.0/15
      198.51.100.0/24 203.0.113.0/24 224.0.0.0/4 240.0.0.0/4
      ::/96 64:ff9b::/96 64:ff9b:1::/48 100::/64 2001::/32 2001:10::/28 2001:db8::/32
      2002::/16 fc00::/7 fe80::/10 ff00::/8
    ].map { |range| IPAddr.new(range) }.freeze

    DEFAULT_PORTS = { "https" => 443, "http" => 80 }.freeze

    class << self
      # Replaceable in tests so that specs never perform real DNS lookups.
      attr_writer :default_resolver

      def default_resolver
        @default_resolver ||= ->(host) { Resolv.getaddresses(host) }
      end

      def public_address?(address)
        ip = address.is_a?(IPAddr) ? address : IPAddr.new(address.to_s)
        ip = ip.native if ip.ipv4_mapped?
        BLOCKED_RANGES.none? { |range| range.family == ip.family && range.include?(ip) }
      rescue IPAddr::InvalidAddressError
        false
      end
    end

    def initialize(allowed_hosts:, allow_http: false, resolver: nil)
      @allowed_hosts = Array(allowed_hosts).map { |h| h.to_s.downcase }.to_set
      @allow_http = allow_http
      @resolver = resolver || self.class.default_resolver
    end

    def validate!(url)
      uri = parse(url)
      host = uri.host.to_s.downcase.delete_suffix(".")
      # Everything downstream (robots.txt, rate limit, the request itself) must
      # see the same host that was checked: "example.com." is "example.com".
      uri.host = host if host.present? && uri.host != host

      reject!(url, "scheme #{uri.scheme.inspect} is not allowed") unless allowed_scheme?(uri.scheme)
      reject!(url, "credentials in URLs are not allowed") if uri.userinfo.present?
      reject!(url, "host is missing") if host.empty?
      reject!(url, "IP address literals are not allowed") if ip_literal?(host)
      reject!(url, "non-default port #{uri.port} is not allowed") unless uri.port == DEFAULT_PORTS[uri.scheme]
      reject!(url, "host #{host} is not on the allow-list") unless @allowed_hosts.include?(host)

      addresses = Array(@resolver.call(host)).map(&:to_s).uniq
      reject!(url, "host #{host} did not resolve") if addresses.empty?
      unsafe = addresses.reject { |address| self.class.public_address?(address) }
      reject!(url, "host #{host} resolves to a non-public address") if unsafe.any?

      Target.new(uri: uri, address: addresses.first)
    end

    def allowed?(url)
      validate!(url)
      true
    rescue UnsafeUrlError
      false
    end

    private

    def parse(url)
      uri = URI.parse(url.to_s.strip)
      reject!(url, "not an absolute http(s) URL") unless uri.is_a?(URI::HTTP)
      uri
    rescue URI::InvalidURIError
      reject!(url, "malformed URL")
    end

    def allowed_scheme?(scheme)
      scheme == "https" || (@allow_http && scheme == "http")
    end

    def ip_literal?(host)
      host.start_with?("[") || host.match?(/\A\d{1,3}(\.\d{1,3}){3}\z/) || host.match?(/\A(0x[0-9a-f]+|\d+)\z/i) || host.include?(":")
    end

    def reject!(url, reason)
      raise UnsafeUrlError.new("Refusing to request #{url.to_s.truncate(200)}: #{reason}", url: url.to_s)
    end
  end
end
