module Shopify
  # One reading of the shop's references and what follows from it in the
  # import layer: the shop's franchises enter the directory, and prepared
  # products that waited for a franchise to be confirmed are looked at again.
  #
  # The shop is only read. Callers: the task shopify:references, and
  # Shopify::ReferenceReading for a push and for the scheduled run.
  # now: the time the reading is stored with (the caller's clock).
  class ReferenceSync
    Result = Data.define(:reading, :franchises, :products_refreshed)

    def self.call(client: Client.new, now: Time.current)
      reading = References.refresh!(client: client, now: now)
      references = References.latest
      type = references.definition("franchise")&.data&.dig("points_to")
      franchises = type ? Franchises::ShopSync.new.call(references.entries(type)) : nil

      refreshed = 0
      PreparedProduct.where(franchise_id: franchises&.changed_ids.to_a).find_each do |prepared|
        Imports::State.refresh!(prepared)
        refreshed += 1
      end
      EventLog.info("shopify.reference_sync", franchises_linked: franchises&.linked, franchises_created: franchises&.created, products_refreshed: refreshed)
      Result.new(reading: reading, franchises: franchises, products_refreshed: refreshed)
    end
  end
end
