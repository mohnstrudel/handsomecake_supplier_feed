module PlainWords
  # What a sentence may promise on this page: the buttons that are there
  # follow from the product's state. prepared: the product the text is about,
  # or nil where no page of a product stands behind it.
  class Context
    attr_reader :prepared, :push

    # look_up: whether a sentence may ask the database about something else
    # than the product: not in a list, where every row would.
    def initialize(prepared: nil, push: nil, look_up: true)
      @prepared = prepared
      @push = push
      @look_up = look_up
    end

    def look_up? = @look_up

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

    # A product that is not ready: what holds it, by its state now. The
    # section "What was found" is there only where something was found.
    def not_ready
      return waits("This product is not ready for the shop yet.", "Do what the page asks for first.") if prepared.nil?
      return waits("This listing now belongs to another product of the shop.", "Go on with that product.") if prepared.joined?
      return waits("This product was taken in for its stock only, so nothing else of it is written.", "There is nothing to do.") if prepared.stock_only?
      return waits("This product is #{prepared.paused? ? 'paused' : 'excluded by a person'}.", "Press \"Release\".") if prepared.held?
      if prepared.excluded?
        why = prepared.exclusion_reasons.first&.dig("code")
        return waits("This product is excluded from the import#{" (#{Reasons.label(why).downcase_first})" if why}.", "There is nothing to do.")
      end
      return waits("A part of the preparation failed.", "Press \"Retry failed steps\" under \"More\".") if prepared.failed?
      return waits("Something about this product is still open.", "Do what stands under \"What was found\".") if prepared.open_review_reasons.any?
      return waits("This product was not prepared yet.", "Press #{PREPARE}.") if prepared.new?
      return waits("The preparation of this product is not finished.", "Look under \"Steps\" for what it waits for.") if prepared.waiting?

      waits("This product was not ready when this was checked.")
    end

    def in_shop? = prepared&.shop_product.present?

    # An image a person may approve (PreparedImage#decision_allowed?).
    def approvable? = prepared.nil? || !look_up? || prepared.images.any? { |image| image.decision_allowed?("approved") }

    # What to do where no image can be used.
    def approve_an_image
      return "Press \"Approve\" at a good image in the \"Gallery\"." if approvable?

      "None of them can be approved. Press \"Exclude from the import\" under \"More\", or wait until the supplier has other images."
    end

    # The button that reads the shop again for the kind of push this is.
    def again = { activation: READ_DRAFT, maintenance: READ_STOCK }.fetch(kind, READ_SHOP)
    def then_again(todo) = "#{todo}, then press #{again}."

    # The same, for a write that has to be made again: the dry run alone sends nothing.
    def again_and_write = PlainWords.look_and_write(again, { activation: WRITE_DRAFT, maintenance: WRITE_STOCK }.fetch(kind, WRITE_PRODUCT))

    # "Prepare again" stands in the menu of a product nobody holds.
    def prepare = prepared&.held? ? "press \"Release\", then #{PREPARE}" : "press #{PREPARE}"

    # A proposal of a successor listing this product still waits with.
    def successor_open? = prepared.nil? || !look_up? || SuccessorCandidate.open.exists?(successor_id: prepared.id)

    private

    def waits(says, todo = nil) = Sentence.new(says: says, todo: todo)

    # What the push was of. One that ended before it began has no action;
    # what was asked for says it.
    def kind
      return @kind if defined?(@kind)

      asked = ShopPushRequest.find_by(shop_push_id: push.id) if push&.id && push.action.nil?
      @kind = if push&.action == Shopify::Push::ACTIVATE || asked&.activation? then :activation
      elsif push&.action == Shopify::Maintenance::MAINTAIN || asked&.maintenance? then :maintenance
      end
    end
  end
end
