module Api
  module V1
    class ErrorsController < ActionController::API
      include BearerAuthentication

      rate_limit to: 600, within: 1.minute, by: -> { request.remote_ip },
                 with: -> { render_api_error(:too_many_requests, "rate_limited", "Too many requests. Retry in a minute.") }

      def not_found
        render_api_error(:not_found, "not_found", "No such API endpoint. See /api/v1/openapi.yaml.")
      end
    end
  end
end
