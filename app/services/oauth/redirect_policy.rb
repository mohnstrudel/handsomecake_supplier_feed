module Oauth
  # Where an authorization response may be sent: https URLs on the hosts named
  # in OAUTH_REDIRECT_HOSTS and nowhere else. Applied when a client is
  # registered and again on every authorization request, so a host removed
  # from the setting stops working without touching the stored client.
  module RedirectPolicy
    module_function

    def allowed?(target)
      uri = target.is_a?(URI::Generic) ? target : URI.parse(target.to_s)
      uri.is_a?(URI::HTTPS) && uri.userinfo.nil? && uri.fragment.nil? &&
        FeedSettings.oauth_redirect_hosts.include?(uri.host.to_s.downcase)
    rescue URI::InvalidURIError
      false
    end

    # The origins the consent form may be redirected to (CSP form-action).
    def origins
      FeedSettings.oauth_redirect_hosts.map { |host| "https://#{host}" }
    end
  end
end
