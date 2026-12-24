# Takes the products a person confirmed on the page "Take in for the stock"
# in for their stock (#51; docs/SHOPIFY.md, "Taken in for the stock").
#
# It reads each product of the shop with a client built to read, queries
# only, and writes this application's tables alone: the prepared product on
# the hold "stock_only", the link and the pairs (OlderProducts::TakeIn). It
# takes no stock over, writes nothing to the shop, asks no model and no
# supplier, and starts no other job. A row is done once: a second run of the
# job finds it finished. It is not retried: the page says what did not
# happen, and a person confirms again.
class StockTakeInJob < ApplicationJob
  queue_as :default

  # domain: the shop the page showed.
  def perform(ids, domain)
    configured = FeedSettings.shopify_configured? && FeedSettings.shopify_shop_domain == domain
    client = Shopify::Client.new if configured
    StockTakeIn.where(id: ids, state: "confirmed").order(units: :desc, id: :asc).each do |ask|
      configured ? OlderProducts::TakeIn.new(ask, client: client).call : ask.finish!("refused", problem: "shop_not_asked")
    end
  end
end
