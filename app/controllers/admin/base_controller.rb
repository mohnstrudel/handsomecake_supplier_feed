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
