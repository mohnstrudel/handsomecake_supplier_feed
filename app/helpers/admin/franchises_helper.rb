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

    # The words of the one button that writes to the shop, which the view
    # ends with the shop's domain: "Confirm and create in ‹domain›". "Not
    # the same" where the row names similar entries of the shop: pressing
    # it is the person's word that it is none of them.
    def entry_action(row)
      action = if row.franchise.proposed? then "confirm and create in"
      elsif row.tried? then "try again in"
      else "create in"
      end
      row.similar.any? ? "Not the same: #{action}" : action.upcase_first
    end

    # The shop's entry was created under another name than the franchise
    # has now: a rename changes the directory only (the entry's name is a
    # value of the shop, which the app never replaces).
    def renamed_since_created?(row)
      row.push&.created? && row.entry.present? && row.entry.name != row.franchise.name
    end
  end
end
