module Admin
  # Every discount a person entered (#16): one page that reads the database
  # (Admin::DiscountList) and changes nothing. A discount is entered, changed
  # and ended on its product's page.
  class DiscountsController < BaseController
    def index
      @list = DiscountList.new(request.query_parameters)
      @rows = @list.page(text_param(:page))
      @pagination = @list.pagination
      @thumbnails = PreparedImage.first_approved_urls(@rows.map { |row| row.prepared.id }.uniq)
    end
  end
end
