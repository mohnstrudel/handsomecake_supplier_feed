module Admin
  # The words of the page "Shop inventory" (#51): a product's status in the
  # shop and what is said of a variant. A status is text; the tone only
  # supports it.
  module InventoryHelper
    # The tone of a status of the shop. One this list does not know reads as it is, in a neutral tone.
    PRODUCT_STATUS_TONES = { "ACTIVE" => :good, "DRAFT" => :info, "ARCHIVED" => :neutral }.freeze

    CONTINUES = "sells when out of stock".freeze
    UNTRACKED = "stock not tracked".freeze
    NOT_STOCKED = "not stocked at this location".freeze
    KEPT = "stock kept by the import".freeze
    PAIRED = "known to the import, stock not kept".freeze

    def inventory_status(status) = badge(status.to_s.downcase, PRODUCT_STATUS_TONES.fetch(status, :neutral))

    # What is said of a variant, in this order: first what a 0 does not stop.
    def inventory_marks(group, item)
      [
        (badge(CONTINUES, :warn) if item.continues?),
        (badge(UNTRACKED, :warn) unless item.tracked),
        (badge(NOT_STOCKED, :neutral) unless item.stocked),
        (if group.kept?(item) then badge(KEPT, :info)
         elsif group.paired?(item) then badge(PAIRED, :neutral)
         end)
      ].compact
    end

    # A number of a level; a variant the location does not stock has none, which is not 0.
    def inventory_number(value) = value.nil? ? tag.span("—", class: "text-muted") : number_with_delimiter(value)

    # How the import knows a product of the shop, as a link to its page there, or nil.
    def inventory_link(group)
      return unless group.link

      words = if group.link.created? then "created by the import"
      elsif group.taken_in? then "taken in for its stock"
      else "linked to a listing"
      end
      path = prepared_product_path(group.link.prepared_product)
      path ? link_to(words, "#{path}#shop", class: "underline") : words
    end
  end
end
