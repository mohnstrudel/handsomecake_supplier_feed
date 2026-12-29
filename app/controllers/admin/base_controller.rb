module Admin
  class BaseController < ApplicationController
    layout "admin"

    before_action :require_admin
    before_action { response.set_header("Cache-Control", "no-store") }

    # The comparison of the older products is worked out one at a time, and this request may not wait for longer.
    rescue_from Admin::InventoryTurn::Busy do
      response.set_header("Retry-After", "5")
      render "admin/shared/busy", status: :service_unavailable, formats: :html
    end

    private

    # A query parameter as plain text. Arrays and hashes ("?page[]=2") count as absent.
    def text_param(name)
      value = params[name]
      value.is_a?(String) ? value.strip.presence : nil
    end
    helper_method :text_param

    # { "12" => "main" }: a form field that has one text per number, of a
    # franchise or of a product of the shop. Anything else in it counts as absent.
    def numbered_param(name) = params[name].is_a?(ActionController::Parameters) ? numbered(params[name].to_unsafe_h) : {}
    def numbered(given) = given.select { |number, value| number.match?(/\A\d+\z/) && value.is_a?(String) }

    def paginate(scope, per_page: 30)
      page = Page.of(text_param(:page), total: scope.except(:select, :order).count, per_page: per_page)
      @pagination = page.to_h
      scope.limit(per_page).offset(page.offset)
    end

    # The same for a list that is worked out as a whole and not a query.
    def page_of(list, per_page: 50)
      page = Page.of(text_param(:page), total: list.size, per_page: per_page)
      @pagination = page.to_h
      page.cut(list)
    end
  end
end
