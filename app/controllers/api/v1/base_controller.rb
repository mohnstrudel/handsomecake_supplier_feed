module Api
  module V1
    class BaseController < ActionController::API
      include BearerAuthentication

      class InvalidParameter < StandardError
        attr_reader :parameter

        def initialize(parameter, message)
          super(message)
          @parameter = parameter
        end
      end

      VIEWS = %w[compact standard full].freeze

      rate_limit to: 600, within: 1.minute, by: -> { request.remote_ip },
                 with: -> { render_api_error(:too_many_requests, "rate_limited", "Too many requests. Retry in a minute.") }

      before_action :authenticate_bearer!

      rescue_from ActiveRecord::RecordNotFound do
        render_api_error(:not_found, "not_found", "The requested resource does not exist.")
      end
      rescue_from InvalidParameter do |error|
        render_api_error(:bad_request, "invalid_parameter", error.message, { parameter: error.parameter })
      end
      rescue_from Api::CursorPaginator::InvalidCursor do
        render_api_error(:bad_request, "invalid_cursor", "The cursor is malformed or belongs to a different request.", { parameter: "cursor" })
      end

      private

      def page_limit(default: FeedSettings.api_page_size_default)
        raw = params[:limit]
        return default if raw.blank?
        raise InvalidParameter.new("limit", "limit must be a positive integer") unless raw.to_s.match?(/\A\d+\z/) && raw.to_i.positive?

        [ raw.to_i, FeedSettings.api_page_size_max ].min
      end

      def time_param(name)
        raw = params[name]
        return nil if raw.blank?

        text = raw.to_s.strip
        text = "#{text}T00:00:00" if text.match?(/\A\d{4}-\d{2}-\d{2}\z/)
        # Without a zone the timestamp is UTC, whatever the server's own zone is.
        text = "#{text}Z" if text.match?(/\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?\z/)
        Time.iso8601(text)
      rescue ArgumentError
        raise InvalidParameter.new(name.to_s, "#{name} must be an ISO 8601 timestamp, for example 2026-12-01T00:00:00Z")
      end

      def list_param(name, allowed)
        raw = params[name]
        return nil if raw.blank?

        values = raw.to_s.split(",").map { |value| value.strip.downcase }.reject(&:empty?).uniq
        unknown = values - allowed
        raise InvalidParameter.new(name.to_s, "#{name} must be one of: #{allowed.join(', ')}") if unknown.any?

        values
      end

      def supplier_param
        slug = params[:supplier].to_s.strip.downcase
        return nil if slug.empty?

        # The value is not echoed: whatever a client sent by mistake stays out of responses.
        Supplier.find_by(slug: slug) or raise InvalidParameter.new("supplier", "Unknown supplier. See GET /api/v1/suppliers for the valid slugs.")
      end

      def view
        @view ||= begin
          value = (params[:view].presence || (ActiveModel::Type::Boolean.new.cast(params[:compact]) ? "compact" : "standard")).to_s.downcase
          raise InvalidParameter.new("view", "view must be one of: #{VIEWS.join(', ')}") unless VIEWS.include?(value)

          value
        end
      end

      def render_page(page, serialized, order:)
        render json: {
          data: serialized,
          meta: { next_cursor: page.next_cursor, has_more: page.has_more, limit: page.limit, count: serialized.size, order: order }
        }
      end
    end
  end
end
