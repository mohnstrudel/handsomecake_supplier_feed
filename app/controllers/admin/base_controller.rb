module Admin
  class BaseController < ApplicationController
    layout "admin"

    before_action :require_admin
    before_action { response.set_header("Cache-Control", "no-store") }

    private

    # A query parameter as plain text. Arrays and hashes ("?page[]=2") count as absent.
    def text_param(name)
      value = params[name]
      value.is_a?(String) ? value.strip.presence : nil
    end
    helper_method :text_param

    def paginate(scope, per_page: 30)
      page = [ text_param(:page).to_i, 1 ].max
      total = scope.except(:select, :order).count
      pages = [ (total / per_page.to_f).ceil, 1 ].max
      page = [ page, pages ].min
      @pagination = { page: page, pages: pages, total: total, per_page: per_page }
      scope.limit(per_page).offset((page - 1) * per_page)
    end
  end
end
