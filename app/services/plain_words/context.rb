module PlainWords
  # What a sentence may promise on this page: the buttons that are there
  # follow from the product's state. prepared: the product the text is about,
  # or nil where no page of a product stands behind it.
  class Context
    attr_reader :prepared, :push

    def initialize(prepared: nil, push: nil)
      @prepared = prepared
      @push = push
    end

    # "Finish review" stands in the menu while the product is in review and
    # nothing holds it (admin/preparations/_menu).
    def finishable? = prepared.nil? || (prepared.review? && !prepared.held?)

    # What to do about a finding a person may accept. check: what to look at
    # first; if_so: when it may be accepted.
    def accept(check, if_so = "it is right")
      return "#{check}." if prepared && (prepared.excluded? || prepared.held?)
      return "#{check}. If #{if_so}, press #{FINISH}." if finishable?

      "#{check}. If #{if_so}, you can press #{FINISH} once the preparation is complete."
    end

    def in_shop? = prepared&.shop_product.present?

    # An image a person may approve (PreparedImage#decision_allowed?).
    def approvable? = prepared.nil? || prepared.images.any? { |image| image.decision_allowed?("approved") }

    # What to do where no image can be used.
    def approve_an_image
      return "Press \"Approve\" at a good image in the \"Gallery\"." if approvable?

      "None of them can be approved. Press \"Exclude from the import\" under \"More\", or wait until the supplier has other images."
    end

    # The button that reads the shop again for the kind of push this is.
    def again
      case push&.action
      when Shopify::Push::ACTIVATE then READ_DRAFT
      when Shopify::Maintenance::MAINTAIN then READ_STOCK
      else READ_SHOP
      end
    end

    def then_again(todo) = "#{todo}, then press #{again}."
  end
end
