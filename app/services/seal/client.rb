module Seal
  # The one way the application talks to Seal's Merchant API.
  #
  # * Requests go through Http::Client.for_service with Seal's host as the
  #   only one (AGENTS.md, rule 6). The token travels in the X-Seal-Token
  #   header and nowhere else.
  # * The client reads only. Adding products to a rule is refused before
  #   anything is sent, unless the client was built with allow_writes: true.
  #   Three places do that: the task shopify:push and ShopPushJob, for a
  #   write a person confirmed, and Imports::Automation::Writer, the
  #   scheduled run's creation of a draft in the stages drafts and activate
  #   (AGENTS.md). Its maintenance run of the stock alone and its
  #   activation of a draft get a client that reads, and FranchisePushJob,
  #   the fourth place that writes to Shopify, builds no Seal client.
  # * A change is sent once at the transport level: its HTTP client retries
  #   nothing after a timeout, a failed connection or a 5xx, since the
  #   request may have been carried out (max_retries: 0). Reading keeps the
  #   HTTP client's retries.
  # * Only "append" exists as a change. Seal's "edit rule" replaces the
  #   products of a rule with the list it is given; this client has no call
  #   for it, so that a mistake cannot empty the rule.
  class Client
    HOST = "app.sealsubscriptions.com".freeze
    BASE = "https://#{HOST}/shopify/merchant/api".freeze
    USER_AGENT = "HandsomeCakeSupplierFeed/1.0".freeze
    MAX_RESPONSE_BYTES = 5_000_000
    PAGE_LIMIT = 50

    def initialize(token: FeedSettings.seal_api_token, http: nil, allow_writes: false)
      @token = token
      @given_http = http
      @allow_writes = allow_writes
    end

    def configured? = @token.present?
    def read_only? = !@allow_writes

    # One page of the subscription rules, as Seal answers it.
    def rules_page(page = 1) = get("subscription-rules?page=#{Integer(page)}")

    # One rule with its products, as Seal answers it.
    def rule(id) = get("subscription-rule?id=#{Integer(id)}")

    # Adds products with all their variants to a rule. What the rule has
    # stays. product_ids: Shopify's numeric product IDs.
    def append_products(rule_id:, product_ids:)
      raise ReadOnlyError, "This client only reads. Nothing was sent to Seal." unless @allow_writes

      ids = Array(product_ids).map { |id| Integer(id).to_s }
      raise ArgumentError, "No product was given." if ids.empty?

      body = { "id" => Integer(rule_id), "product_variants" => ids.map { |id| { "product_id" => id, "variant_id" => nil } } }
      answer = request { http_once.put_json("#{BASE}/subscription-rule/append-product-variants", body, headers: headers) }
      EventLog.info("seal.append", rule: Integer(rule_id), products: ids.size)
      answer
    end

    private

    def http
      @http ||= @given_http || Http::Client.for_service(hosts: [ HOST ], max_response_bytes: MAX_RESPONSE_BYTES, user_agent: USER_AGENT)
    end

    # For a change: no retry. A client given an HTTP client of its own (specs) uses that one.
    def http_once
      @http_once ||= @given_http || Http::Client.for_service(hosts: [ HOST ], max_retries: 0, max_response_bytes: MAX_RESPONSE_BYTES, user_agent: USER_AGENT)
    end

    def headers = { "X-Seal-Token" => @token }

    def get(path)
      answer = request { http.get("#{BASE}/#{path}", headers: headers.merge("Accept" => "application/json")) }
      EventLog.info("seal.request", path: path.split("?").first)
      answer
    end

    def request
      raise NotConfiguredError, "Seal is not configured: set SEAL_API_TOKEN." unless configured?

      response = yield
      body = JSON.parse(response.body.to_s)
      raise RequestError.new("Seal answered with something that is not a JSON object.", status: response.status) unless body.is_a?(Hash)
      raise RequestError.new("Seal reports an error: #{message(body)}", status: response.status) if body["success"] == false

      body
    rescue JSON::ParserError
      raise RequestError.new("Seal answered with something that is not JSON.", status: response&.status)
    rescue Http::BlockedError => e
      raise AuthenticationError, "Seal rejected the token (HTTP #{e.status})."
    rescue Http::StatusError => e
      raise RequestError.new("Seal answered HTTP #{e.status}.", status: e.status)
    rescue Http::Error => e
      raise RequestError.new("The request to Seal failed: #{e.class.name.demodulize}.")
    end

    def message(body) = (body["error"] || body["message"] || body["errors"]).to_s.truncate(200).presence || "no message"
  end
end
