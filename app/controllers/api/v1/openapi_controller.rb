module Api
  module V1
    # Serves the OpenAPI document (docs/openapi.yaml) with this deployment's base URL.
    # Public on purpose: it contains no data and lets tools such as ChatGPT Actions import the schema.
    class OpenapiController < ActionController::API
      SPEC_PATH = Rails.root.join("docs/openapi.yaml")

      rate_limit to: 120, within: 1.minute, by: -> { request.remote_ip },
                 with: -> { render json: { error: { code: "rate_limited", message: "Too many requests. Retry in a minute." } }, status: :too_many_requests }

      def show
        document = YAML.safe_load_file(SPEC_PATH)
        document["servers"] = [ { "url" => request.base_url, "description" => "This deployment" } ]

        if request.format.json?
          render json: document
        else
          render plain: document.to_yaml, content_type: "application/yaml"
        end
      end
    end
  end
end
