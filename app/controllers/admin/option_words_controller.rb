module Admin
  # The words of the supplier's options the shop has no entry for, counted
  # (#99): one page that reads the database (Admin::OptionWords). It creates
  # and proposes nothing: the owner adds an edition in Shopify.
  class OptionWordsController < BaseController
    def index
      @list = OptionWords.new(request.query_parameters)
      @words = @list.page(text_param(:page))
      @pagination = @list.pagination
    end
  end
end
