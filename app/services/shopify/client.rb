module Shopify
  # The one way the application talks to Shopify's GraphQL Admin API.
  #
  #   Shopify::Client.new.query("query { shop { name } }").data
  #
  # * Requests go through Http::Client.for_service: the allow-list holds
  #   exactly the shop's domain, a redirect is refused, and no vendor SDK
  #   opens connections of its own (AGENTS.md, rule 6).
  # * The API version is pinned in the URL (SHOPIFY_API_VERSION).
  # * The client reads only. A document that contains a mutation is refused
  #   before anything is sent, unless the client was built with
  #   allow_mutations: true. Four places do that: the task shopify:push
  #   and ShopPushJob, for a write a person confirmed;
  #   Imports::Automation::Writer, the scheduled run's creation of a draft
  #   in the stages drafts and activate, its maintenance run of the stock
  #   alone under IMPORT_AUTOMATION_STOCK, and its activation of a draft it
  #   created itself in the stage activate; and FranchisePushJob, for the
  #   entry of one franchise a person confirmed (#115; AGENTS.md).
  # * "Throttled" is waited out as the API's own cost report says, a limited
  #   number of times.
  # * A document that changes something is sent once at the transport level:
  #   its HTTP client retries nothing (max_retries: 0). A request that timed
  #   out or got a 5xx may have been carried out, and a productSet sent again
  #   would create a second product. Such a request fails, the push records
  #   it, and a person looks in the shop (docs/SHOPIFY.md, "A mutation is sent
  #   once"). A query keeps the HTTP client's retries. Two answers are sent
  #   again for a mutation all the same, as they say it was not carried out:
  #   THROTTLED (Shopify refuses the request before it runs it) and a
  #   rejected token (401/403: refused before anything ran), once.
  # * An answer with errors is an error, also when it carries part of the
  #   data: a caller never works with half an answer without knowing it.
  class Client
    Response = Data.define(:data, :cost)

    USER_AGENT = "HandsomeCakeSupplierFeed/1.0".freeze
    MAX_RESPONSE_BYTES = 5_000_000
    MAX_THROTTLE_WAITS = 6
    # Shopify recommends one second; no single wait is longer than this.
    MIN_WAIT = 1.0
    MAX_WAIT = 30.0
    MESSAGE_LIMIT = 300

    attr_reader :domain, :version

    def initialize(domain: FeedSettings.shopify_shop_domain, version: FeedSettings.shopify_api_version, token: nil, http: nil,
                   allow_mutations: false, sleeper: Http::Client.default_sleeper)
      @domain = domain
      @version = version
      @token = token || AccessToken.new(domain: domain)
      @given_http = http
      @allow_mutations = allow_mutations
      @sleeper = sleeper
    end

    def configured? = @domain.present? && @token.available?
    def read_only? = !@allow_mutations
    def endpoint = "https://#{@domain}/admin/api/#{@version}/graphql.json"

    def query(document, variables = {})
      raise NotConfiguredError, "Shopify is not configured: set SHOPIFY_SHOP_DOMAIN and the app's credentials." unless configured?
      unless @allow_mutations || Document.read_only?(document)
        raise ReadOnlyError, "This client only reads. The document contains #{Document.operations(document).uniq.join(', ').presence || 'no operation'}."
      end

      waits = 0
      renewed = false
      loop do
        outcome = attempt(document, variables, once: !Document.read_only?(document))
        return outcome if outcome.is_a?(Response)

        kind, detail = outcome
        if kind == :rejected && @token.renewable? && !renewed
          # A token can be revoked before its time is up. One new token, one more try.
          renewed = true
          @token.renew!
        elsif kind == :rejected
          raise AuthenticationError, "Shopify rejected the access token (HTTP #{detail})."
        else
          waits += 1
          raise ThrottledError, "Shopify still throttles the request after #{MAX_THROTTLE_WAITS} waits." if waits > MAX_THROTTLE_WAITS

          @sleeper.call(detail)
        end
      end
    end

    private

    def http
      @http ||= @given_http || Http::Client.for_service(hosts: [ @domain ], max_response_bytes: MAX_RESPONSE_BYTES, user_agent: USER_AGENT)
    end

    # For a document that changes something: no retry after a timeout, a
    # failed connection, a 5xx or a 429. A client given an HTTP client of its
    # own (specs) uses that one for both.
    def http_once
      @http_once ||= @given_http || Http::Client.for_service(hosts: [ @domain ], max_retries: 0, max_response_bytes: MAX_RESPONSE_BYTES, user_agent: USER_AGENT)
    end

    # A Response, [ :rejected, status ] or [ :throttled, seconds to wait ].
    # once: the document changes something; it goes out without a retry.
    def attempt(document, variables, once:)
      response = (once ? http_once : http).post_json(endpoint, { "query" => document, "variables" => variables }, headers: { "X-Shopify-Access-Token" => @token.value })
      interpret(response, Document.name(document))
    rescue Http::BlockedError => e
      [ :rejected, e.status ]
    rescue Http::RateLimitedError
      # The HTTP client has waited and tried again already, for a query.
      raise RateLimitedError, "Shopify is rate limiting requests (HTTP 429)."
    rescue Http::NotFoundError => e
      raise RequestError.new("Shopify knows no API at #{endpoint} (HTTP #{e.status}): check SHOPIFY_SHOP_DOMAIN and SHOPIFY_API_VERSION.", status: e.status)
    rescue Http::StatusError => e
      raise RequestError.new("Shopify answered HTTP #{e.status}.", status: e.status)
    rescue Http::Error => e
      raise RequestError.new("The request to Shopify failed: #{e.class.name.demodulize}.")
    end

    def interpret(response, name)
      body = parse(response.body) or raise RequestError.new("Shopify answered with something that is not a JSON object.", status: response.status)
      cost = body.dig("extensions", "cost")
      errors = Array(body["errors"]).grep(Hash)
      codes = errors.filter_map { |error| error.dig("extensions", "code") }

      if codes.include?("THROTTLED")
        EventLog.info("shopify.throttled", operation: name, requested: cost&.dig("requestedQueryCost"))
        return [ :throttled, wait_for(cost) ]
      end
      EventLog.info("shopify.request", operation: name, cost: cost&.dig("actualQueryCost"), available: cost&.dig("throttleStatus", "currentlyAvailable"), errors: errors.size)
      return Response.new(data: body["data"], cost: cost) if errors.empty? && body.key?("data")

      message = errors.filter_map { |error| error["message"] }.join(" | ").truncate(MESSAGE_LIMIT).presence || "Shopify returned no data."
      raise AccessDeniedError, message if codes.include?("ACCESS_DENIED")

      raise GraphqlError.new(message, codes: codes)
    end

    def parse(body)
      data = JSON.parse(body.to_s)
      data if data.is_a?(Hash)
    rescue JSON::ParserError
      nil
    end

    # Until the bucket holds what the query was estimated to cost.
    def wait_for(cost)
      status = cost.is_a?(Hash) ? cost["throttleStatus"].to_h : {}
      missing = cost.to_h["requestedQueryCost"].to_f - status["currentlyAvailable"].to_f
      rate = status["restoreRate"].to_f
      return MIN_WAIT unless missing.positive? && rate.positive?

      (missing / rate).ceil(1).clamp(MIN_WAIT, MAX_WAIT)
    end
  end
end
