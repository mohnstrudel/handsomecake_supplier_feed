require "faraday"
require "faraday/net_http"

module Http
  # Net::HTTP adapter that connects to the address already validated by
  # Http::UrlGuard while keeping the hostname for TLS (SNI, certificate check)
  # and the Host header.
  class PinnedNetHttpAdapter < Faraday::Adapter::NetHttp
    def net_http_connection(env)
      super.tap do |http|
        address = env[:request]&.context&.dig(:pinned_address)
        http.ipaddr = address if address.present?
      end
    end
  end
end
