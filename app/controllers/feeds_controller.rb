# GET /feed.xml (RSS 2.0) and GET /feed.json (JSON Feed 1.1).
# Protected with the same Bearer token as the API unless FEEDS_PUBLIC=true.
class FeedsController < ActionController::API
  include BearerAuthentication

  DEFAULT_ITEMS = 50
  MAX_ITEMS = 200

  rate_limit to: 120, within: 1.minute, by: -> { request.remote_ip },
             with: -> { render_api_error(:too_many_requests, "rate_limited", "Too many requests. Retry in a minute.") }

  before_action :authenticate_bearer!, unless: -> { FeedSettings.feeds_public? }

  def show
    scope = Product.published.includes(:supplier, :images, :variants)
    supplier = nil
    if params[:supplier].present?
      supplier = Supplier.find_by(slug: params[:supplier].to_s.downcase)
      return render_api_error(:bad_request, "invalid_parameter", "Unknown supplier.", { parameter: "supplier" }) unless supplier

      scope = scope.where(supplier: supplier)
    end

    limit = params[:limit].to_s.match?(/\A\d+\z/) ? params[:limit].to_i.clamp(1, MAX_ITEMS) : DEFAULT_ITEMS
    products = scope.order(published_at: :desc, id: :desc).limit(limit).to_a
    builder = Feeds::Builder.new(
      products,
      title: supplier ? "#{supplier.name} – new products" : "HandsomeCake Supplier Feed – new products",
      home_url: root_url, feed_url: request.original_url.split("?").first
    )

    if request.format.json?
      render json: builder.json, content_type: "application/feed+json"
    else
      render xml: builder.rss, content_type: "application/rss+xml"
    end
  end
end
