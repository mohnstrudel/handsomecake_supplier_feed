require "digest"
require "tempfile"

module Images
  # The visual fingerprint of one small picture behind an address (#165): a
  # card's picture as the supplier's catalogue shows it, or a small rendition
  # of a picture of the shop.
  #
  #   files = Images::SmallFile.of_supplier(supplier)
  #   files.read(url)   # => Result(fingerprint, sha256, byte_size)
  #
  # The file is fetched once through Http::Client, lies in a temporary file
  # while Images::Processor reads it, and is gone when that is done; nothing
  # is recorded here. An address is used as it was stored: none is made up.
  # Original files of a gallery are Images::Download's.
  #
  # Only small files are opened: MAX_BYTES as they arrive, MAX_PIXELS by the
  # file's header, before its pixels are read. libvips keeps the memory of a
  # picture until Ruby collects the object, which it does not do by itself in
  # time (#149), so every COLLECT_EVERY pictures a collection runs.
  class SmallFile
    Result = Data.define(:fingerprint, :sha256, :byte_size)

    MAX_BYTES = 4_000_000
    MAX_PIXELS = 6_000_000
    COLLECT_EVERY = 25
    # A request is sent once: what failed is asked for another time.
    TIMEOUT = 15
    # The one host the shop's API gives the address of a picture at.
    SHOP_HOST = "cdn.shopify.com".freeze
    SHOP_INTERVAL = 0.2

    # The host refused: whoever reads stops, and asks for nothing further.
    REFUSALS = [ Http::BlockedError, Http::RateLimitedError, Http::RobotsDisallowedError ].freeze

    # No answer about the picture itself, so it may go well another time. The
    # classes themselves: "not found" is a StatusError and is an answer.
    UNANSWERED = [ Http::RequestFailedError, Http::StatusError, PageInsteadError ].freeze
    PAGES = %w[text/html application/xhtml+xml].freeze

    class << self
      def unanswered?(error) = UNANSWERED.any? { |kind| error.instance_of?(kind) }

      # Whether an address of the shop's API is at that host: no other is asked for or shown.
      def at_the_shop?(url)
        uri = URI.parse(url.to_s)
        uri.is_a?(URI::HTTPS) && uri.userinfo.nil? && uri.host == SHOP_HOST
      rescue URI::InvalidURIError
        false
      end

      # The supplier's client: its allow-list, its asset interval, its robots policy.
      def of_supplier(supplier)
        new(Http::Client.for_supplier(supplier, max_retries: 0, read_timeout: TIMEOUT), hosts: supplier.allowed_hosts)
      end

      # A client that knows Shopify's CDN alone, and gets no credential.
      def of_shop
        new(Http::Client.for_service(hosts: [ SHOP_HOST ], interval: SHOP_INTERVAL, max_retries: 0, read_timeout: TIMEOUT, user_agent: Shopify::Client::USER_AGENT), hosts: [ SHOP_HOST ])
      end
    end

    def initialize(http, hosts:, processor: Processor.new)
      @http = http
      @hosts = hosts
      @processor = processor
      @opened = 0
    end

    # Raises one of REFUSALS, another Http::Error, or an Images::Error.
    def read(url)
      open(url) { |path, sha256, bytes| Result.new(fingerprint: fingerprint(path).to_s, sha256: sha256, byte_size: bytes) }
    end

    # The file itself, for as long as the block runs: its path, its SHA-256 and
    # its size. It may be opened: it is a small picture and was decoded whole,
    # so one that breaks off after a good header raises here (ProcessingError),
    # and not where several pictures are put together.
    def file(url)
      open(url) do |path, sha256, bytes|
        info = small!(path)
        @processor.load(path, box: [ info.width, info.height ].max)
        yield path, sha256, bytes
      end
    end

    private

    def open(url)
      response = fetch(url)
      body = response.body
      type = response.content_type
      raise PageInsteadError, "#{url} delivered a web page (#{body.bytesize} bytes), not an image" if PAGES.include?(type.to_s.downcase)
      raise NotAnImageError, "#{url} delivered #{type.presence || 'no content type'} (#{body.bytesize} bytes), not an image" unless type.start_with?("image/") && body.bytesize.positive?

      Tempfile.create("small-picture-", binmode: true) do |file|
        file.write(body)
        file.flush
        yield file.path, Digest::SHA256.hexdigest(body), body.bytesize
      end
    end

    def fetch(url)
      @http.get_binary(url, headers: { "Accept" => "image/*" }, max_bytes: MAX_BYTES)
    rescue Http::UnsafeUrlError => e
      # An address of ours whose host has no public address just now: a
      # matter of the name service, not of the picture.
      raise e unless ours?(url) && ours?(e.url)

      raise Http::RequestFailedError.new(e.message, url: e.url)
    end

    def ours?(url)
      uri = URI.parse(url.to_s)
      uri.is_a?(URI::HTTPS) && uri.userinfo.nil? && uri.port == 443 && @hosts.include?(uri.host.to_s.downcase)
    rescue URI::InvalidURIError
      false
    end

    def small!(path)
      info = @processor.info(path)
      raise TooLargeError, "#{info.width} x #{info.height} pixels, more than the #{MAX_PIXELS} of a small picture" if info.width * info.height > MAX_PIXELS

      info
    end

    def fingerprint(path)
      small!(path)
      @processor.fingerprint(path)
    ensure
      @opened += 1
      GC.start if (@opened % COLLECT_EVERY).zero?
    end
  end
end
