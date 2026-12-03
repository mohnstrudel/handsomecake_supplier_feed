# Bearer-token authentication for machine consumers (REST API and feeds).
#
# Tokens come from the environment (API_TOKEN / API_TOKENS) and are accepted
# only in the Authorization header: never in the URL, where they would leak
# into logs, browser history and referrers.
module BearerAuthentication
  extend ActiveSupport::Concern

  URL_TOKEN_PARAMS = %w[token api_token api_key access_token key].freeze

  private

  def authenticate_bearer!
    if (URL_TOKEN_PARAMS & request.query_parameters.keys).any?
      return render_api_error(:bad_request, "token_in_url", "API tokens must be sent in the Authorization header, never in the URL.")
    end

    tokens = FeedSettings.api_tokens
    if tokens.empty?
      return render_api_error(:service_unavailable, "api_not_configured", "No API token is configured on the server (API_TOKEN).")
    end

    provided = request.authorization.to_s[/\ABearer\s+(\S+)\s*\z/i, 1]
    return if provided.present? && tokens.any? { |token| secure_token_match?(token, provided) }

    response.set_header("WWW-Authenticate", 'Bearer realm="supplier-feed"')
    render_api_error(:unauthorized, "unauthorized", "A valid Bearer token is required.")
  end

  # Compare digests so that neither token length nor content leaks through timing.
  def secure_token_match?(expected, provided)
    ActiveSupport::SecurityUtils.secure_compare(Digest::SHA256.hexdigest(expected), Digest::SHA256.hexdigest(provided))
  end

  def render_api_error(status, code, message, details = nil)
    body = { error: { code: code, message: message } }
    body[:error][:details] = details if details.present?
    render json: body, status: status
  end
end
