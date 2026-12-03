# Resource indicators (RFC 8707). MCP clients name the server they want a token
# for in the `resource` parameter of the authorization and token requests. This
# authorization server issues tokens for one resource only, its own MCP
# endpoint, so a request that names anything else is refused instead of being
# answered with a token the client would use elsewhere.
module OauthResourceIndicator
  extend ActiveSupport::Concern

  INVALID_TARGET = "The requested resource is not served by this authorization server.".freeze

  private

  def known_resource?
    value = params[:resource]
    value.blank? || (value.is_a?(String) && FeedMcp.resource?(value, request))
  end
end
