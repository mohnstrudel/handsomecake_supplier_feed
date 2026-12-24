module Admin
  # The words of the page "Franchises" for what the shop has of a franchise
  # and what came of the latest attempt to create its entry (#115;
  # FranchisePush). A status is said in words; the tone only supports it.
  module FranchisesHelper
    ATTEMPTS = {
      "created" => [ "created", :good ], "linked" => [ "already there, linked", :good ], "similar" => [ "not created: similar entry", :warn ],
      "blocked" => [ "not created", :bad ], "refused" => [ "not created: refused by the shop", :bad ], "failed" => [ "not created: request failed", :bad ],
      "unknown" => [ "not known: look in Shopify", :warn ]
    }.freeze

    # The badge of an attempt: what came of it, or that it is under way,
    # was dropped or broke off.
    def attempt_badge(push)
      return badge(*ATTEMPTS.fetch(push.status)) if push.finished?
      return badge("creating…", :info) if push.pending?

      push.started_at ? badge(*ATTEMPTS.fetch("unknown")) : badge("not created: never taken up", :bad)
    end

    # What a person reads below the badge of an attempt that did not end
    # with the entry: the attempt's own sentence, or what is known of one
    # that never finished.
    def attempt_detail(push)
      return push.detail if push.finished?
      return nil if push.pending?

      push.started_at ? FranchisePush::NEVER_FINISHED : FranchisePush::NEVER_TAKEN_UP
    end

    # How much of the latest attempt the row shows. All of it while the
    # franchise has no entry, and while its entry is the one the attempt
    # gave it. Nothing where the entry came another way since (made by
    # hand and read, or a person said which one it is), or where a person
    # forgot the link the attempt made: the attempt's sentence would be
    # about something that no longer holds. :settled where the attempt did
    # not know what the shop did, the franchise is linked to its entry, and
    # a later reading of the shop shows that entry under the name.
    def attempt_shown(row)
      push = row.push or return :none
      return (push.in_shop? ? :none : :all) unless row.in_shop?
      return :all if push.pending?
      return :none unless push.shopify_metaobject_id.present? && push.shopify_metaobject_id == row.franchise.shopify_metaobject_id
      return :all unless push.unknown?

      read_since?(row) ? :settled : :all
    end

    # What a person can do after an attempt whose outcome is not known,
    # from what holds now: a stored sentence names no button.
    def attempt_hint(row, list)
      push = row.push
      return nil if push.nil? || push.pending? || row.in_shop? || !(push.unknown? || push.interrupted?)
      return "\"Try again\" is safe: it reads the shop first, and links the entry if it is there." if list.creates?

      "If it is there, open a product's page and press \"Read the shop's entries again\": it is linked then."
    end

    # The words of the one button that writes to the shop, which the view
    # ends with the shop's domain: "Confirm and create "Sakamoto Days" in
    # ‹domain›". It names what is created: the name the franchise has, not
    # one typed into the field beside it and not saved. "Not the same"
    # where the row names similar entries of the shop: pressing it is the
    # person's word that it is none of them.
    def entry_action(row)
      name = "“#{row.franchise.name}”"
      action = row.franchise.proposed? ? "confirm and create #{name} in" : "create #{name} in"
      return "Not the same: #{action}" if row.similar.any?

      row.tried? && !row.franchise.proposed? ? "Try again: #{action}" : action.upcase_first
    end

    # The shop's entry was created under another name than the franchise
    # has now: a rename changes the directory only (the entry's name is a
    # value of the shop, which the app never replaces).
    def renamed_since_created?(row)
      row.push&.created? && row.entry.present? && row.entry.name != row.franchise.name
    end

    # What the form preselects for a franchise nobody sorted, and from
    # what (#121): the number of the shop's products of it in the latest
    # reading. A hint, in words that say so.
    def standing_proposal(row)
      proposed = row.proposed_standing
      return "Proposed: #{proposed}. The shop's products of it are not known here." if row.shop_products.nil?

      "Proposed: #{proposed}. The shop has #{pluralize(row.shop_products, 'product')} of it."
    end

    private

    # The entry's row comes from a reading of the shop, not from the
    # attempt that added it, and has the franchise's name.
    def read_since?(row)
      row.entry.present? && !row.entry.data.key?(Shopify::References::ADDED) && Franchises::Similarity.same?(row.entry.name, row.franchise.name)
    end
  end
end
