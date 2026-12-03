# The read-only MCP endpoint (Model Context Protocol) through which AI clients
# such as ChatGPT read the feed. Authentication is OAuth 2.1; the endpoint, the
# authorization server and the discovery documents live in this application.
#
# Nothing in here writes product, synchronisation or checkpoint data, enqueues
# a job or contacts a supplier.
module FeedMcp
  PATH = "/mcp".freeze
  # The scope that grants read access to the feed.
  SCOPE = "feed:read".freeze
  # Requested by clients that want a refresh token; it grants nothing by itself.
  OFFLINE_SCOPE = "offline_access".freeze
  SERVER_NAME = "handsomecake-supplier-feed".freeze
  SERVER_TITLE = "HandsomeCake Supplier Feed".freeze
  SERVER_VERSION = "1.0.0".freeze

  module_function

  # The issuer identifier of the authorization server: the origin the request
  # arrived at. Nothing is hard-coded, so the same build serves any hostname
  # (production restricts the accepted hostnames with APP_HOST).
  def issuer(request)
    request.base_url
  end

  # The canonical resource identifier (RFC 8707): the URL clients connect to.
  def resource(request)
    "#{issuer(request)}#{PATH}"
  end

  # OAuth 2.0 Protected Resource Metadata (RFC 9728).
  def resource_metadata(request)
    MCP::Server::OAuth::ProtectedResourceMetadata.new(
      resource: resource(request),
      authorization_servers: [ issuer(request) ],
      scopes_supported: [ SCOPE ],
      resource_name: SERVER_TITLE
    )
  end

  # Whether a `resource` parameter of an OAuth request names this endpoint.
  def resource?(value, request)
    value.to_s.chomp("/").casecmp?(resource(request))
  end
end
