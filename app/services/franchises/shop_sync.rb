module Franchises
  # Takes the franchises the shop has into the directory. A franchise of the
  # shop is confirmed by being there: no person has to confirm it again, and
  # a proposal of a model that names the same franchise becomes that entry.
  #
  # The directory keeps its own spelling of a name it already has (titles
  # are built from it); the shop's spelling is added as another one.
  class ShopSync
    Result = Data.define(:linked, :created, :duplicates, :changed_ids)

    def initialize(directory: Directory.new)
      @directory = directory
    end

    # entries: the shop's franchise entries (ShopReference rows).
    def call(entries)
      linked = created = 0
      duplicates = []
      changed = []

      entries.sort_by(&:shop_id).each do |entry|
        franchise = Franchise.find_by(shopify_metaobject_id: entry.shop_id) || @directory.find(entry.name)
        if franchise.nil?
          franchise = @directory.register(name: entry.name, origin: "shop", status: "confirmed")
          created += 1
        elsif franchise.shopify_metaobject_id.present? && franchise.shopify_metaobject_id != entry.shop_id
          # Two entries of the shop with one name: the first one stays.
          duplicates << entry.name
          next
        end

        @directory.add_alias(franchise, entry.name)
        next if franchise.confirmed? && franchise.shopify_metaobject_id == entry.shop_id

        franchise.update!(status: "confirmed", shopify_metaobject_id: entry.shop_id)
        linked += 1
        changed << franchise.id
      end

      Result.new(linked: linked, created: created, duplicates: duplicates, changed_ids: changed)
    end
  end
end
