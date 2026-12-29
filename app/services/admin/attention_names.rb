module Admin
  # Who waits, behind each reason of "Waits for a person" (#111): the first
  # three of the list the reason's row links to, taken from that list's own
  # reader (ImportList, CatalogList, FranchiseList) with the row's own
  # parameters. The number and the names can therefore not disagree, and a
  # name stands here in the order the list has. The parameters of a row are
  # LISTS' and nowhere else's: the row's address is made from them.
  class AttentionNames
    # reason => [ the list, its parameters ]
    LISTS = {
      failed: [ :imports, { state: "failed" } ],
      review: [ :imports, { state: "review" } ],
      side_waited_out: [ :imports, { draft: Imports::Automation::DraftCheck::WAITED_OUT } ],
      successors_proposed: [ :imports, { successor: "proposed" } ],
      franchises_to_confirm: [ :franchises, {} ],
      franchises_not_sorted: [ :franchises, { anchor: "sorting" } ],
      gone: [ :imports, { shop: "gone" } ],
      something_open: [ :imports, { shop: "open" } ],
      needs_review: [ :products, { flag: "needs_review" } ],
      unknown_price: [ :products, { flag: "unknown_price" } ],
      missing_images: [ :products, { flag: "missing_images" } ],
      details_failed: [ :products, { status: "failed" } ]
    }.freeze
    SHOWN = 3

    # shop: the page's own Admin::ShopNumbers, whose list of franchises
    # gave the two numbers of franchises.
    def initialize(shop: ShopNumbers.new)
      @shop = shop
    end

    # The first products or franchises of a reason: PreparedProduct with its
    # sources, Product, or Franchise, as the list has them. A fixed number
    # of queries, whatever the length of the list.
    def of(reason)
      list, params = LISTS.fetch(reason)
      case list
      when :imports then ImportList.new(params).first(SHOWN)
      when :products then CatalogList.new(params).first(SHOWN)
      when :franchises then reason == :franchises_to_confirm ? @shop.franchise_list.first_proposed(SHOWN) : @shop.franchise_list.first_unsorted(SHOWN)
      end
    end
  end
end
