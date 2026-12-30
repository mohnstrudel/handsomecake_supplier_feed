module Admin
  # The own units of every variant the import keeps, as the app counts them
  # and as StoreMate says (#21; docs/SHOPIFY.md, "What StoreMate says, variant
  # by variant"), reached from the page "Purchases". It reads the database
  # only, and there is nothing to press: the numbers are shown.
  class StoremateCountsController < BaseController
    def index
      reading = StoremateUpload.reading
      comparison = Stock::Storemate::Comparison.new(reading: reading)
      @numbers = comparison.numbers
      @known_until = reading&.known_until
      @list = Stock::Storemate::Comparison::LISTS.key?(text_param(:list)) ? text_param(:list) : Stock::Storemate::Comparison::LISTS.keys.first
      @rows = comparison.rows(paginate(comparison.list(@list), per_page: 50))
    end
  end
end
