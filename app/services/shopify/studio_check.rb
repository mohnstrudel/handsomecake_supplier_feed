module Shopify
  # What the scheduled run asks the shop before it creates a studio's entry
  # (#159): every studio of the shop, read anew (EntryReading), and which of
  # them is the studio, or may be under another spelling (StudioNames).
  #
  #   Shopify::StudioCheck.call(client: client, type: type, name: "BanLia")   # => [ "BonLia" ], the names found
  #
  # What it finds is kept in the stored references, so that the next plan
  # points at the entry, or names it as alike (ProductPlan, "studio_alike").
  # It sends queries only. A reading that is not complete raises
  # (EntryReading::Incomplete), and so does an error of the client: nothing
  # may be created then.
  #
  # Two callers: Imports::Automation::Drafts, before the attempt's row, so
  # that a find does not cost the product its one attempt; and
  # Imports::Automation::Writer, right before the entry is created. A
  # person's push does not ask: the person reads the studio on the page.
  module StudioCheck
    module_function

    def call(client:, type:, name:, now: Time.current)
      mine = StudioNames.read(name)
      key = References.key(name)
      found = EntryReading.call(client: client, type: type).select { |entry| References.key(entry["name"]) == key || StudioNames.alike(mine, entry["name"]) }
      found.each { |entry| References.keep_entry(type: type, shop_id: entry["id"], handle: entry["handle"], name: entry["name"], now: now) }
      found.map { |entry| entry["name"] }
    end
  end
end
