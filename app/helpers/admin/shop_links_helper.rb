module Admin
  # How a list says whether a listing is in the shop (Admin::ShopLinks): one
  # sentence, the mark's tooltip and its text for screen readers; and the
  # word in sight beside the mark (#77, PR 3). Of a prepared product that is
  # not in the shop both say what happens next (Admin::ShopOutlook, #158),
  # where they are handed the outlook.
  module ShopLinksHelper
    # The shop's status of a product, as the shop states it.
    STATUS_WORDS = { "ACTIVE" => "Active", "DRAFT" => "Draft", "ARCHIVED" => "Archived" }.freeze

    # What the latest dry run of a prepared product says (Admin::ShopLinks::DRY_RUNS), in the words of the filter "Shop".
    DRY_RUN_WORDS = {
      "would_create" => "Dry run: would create", "would_complete" => "Dry run: would add what is missing", "dry_run_blocked" => "Dry run: something in the way",
      "nothing_to_send" => "Dry run: nothing to send"
    }.freeze

    # What happens next, as the word beside the mark (Admin::ShopOutlook::KINDS).
    OUTLOOK_WORDS = {
      "joined" => "Joined", "excluded" => "Excluded", "paused" => "Paused", "failed" => "Failed", "preparing" => "In preparation", "review" => "In review",
      "planned" => "Planned", "waits" => "Ready, waits for you"
    }.freeze

    def shop_link_text(entry, outlook = nil)
      return "Not in the shop: not prepared yet" unless entry.prepared?
      return outlook ? outlook_text(outlook) : "Not in the shop" unless entry.in_shop?

      status = entry.status ? "#{entry.status.downcase}, read #{entry.read_at.utc.strftime('%-d %b %Y %H:%M UTC')}" : "status not read yet"
      "In the shop: #{status}, #{entry.created? ? 'created by the app' : 'the shop had it before'}"
    end

    # The supplier catalog's word: "Active", "Draft", "Archived", "In shop"
    # while no push has read the status, "Not prepared", and for a prepared
    # product that is not in the shop what happens next (OUTLOOK_WORDS).
    def shop_word(entry, outlook = nil)
      return "Not prepared" unless entry.prepared?
      return outlook ? OUTLOOK_WORDS.fetch(outlook.kind) : "Not in shop" unless entry.in_shop?

      entry.status ? status_word(entry.status) : "In shop"
    end

    # The word as it stands in a row: marked where a person is asked for
    # something. The marker is a span within the word's own, so that it
    # follows the words where they take two lines.
    def marked_shop_word(word, outlook, **options) = tag.span(outlook&.waits? ? tag.span(word, class: "mark-wait") : word, **options)

    # The line under the word, why it says so, or nil.
    def shop_why(outlook) = (outlook_why(outlook) if outlook)&.upcase_first

    # Shop import's words for a prepared product, the first beside the mark:
    # the shop's status, or what happens next with a product that is not in
    # the shop, in the supplier catalog's words, and why; "something open"
    # where its latest push left something open (Admin::ShopLinks.open_among);
    # what its latest dry run says (Admin::ShopLinks.dry_run_verdicts), unless
    # the line before says already what that found in the way. Why a product
    # is excluded stands under "Open" in the same row, and not here again.
    def prepared_shop_words(entry, open:, verdict:, outlook: nil)
      first = entry.in_shop? && entry.status.nil? ? "In shop, status not read" : shop_word(entry, outlook)
      said = outlook&.code == "dry_run_blocked"
      why = shop_why(outlook) unless outlook&.kind == "excluded"
      [ first, why, ("Something open" if open && entry.in_shop?), (DRY_RUN_WORDS[verdict] unless said) ].compact
    end

    private

    def status_word(status) = STATUS_WORDS.fetch(status) { status.to_s.capitalize }

    def outlook_why(outlook) = outlook.why || (PlainWords::Reasons.label(outlook.code) if outlook.kind == "excluded" && outlook.code)

    # The word and the line under it as one sentence.
    def outlook_text(outlook)
      why = outlook_why(outlook)&.then { |words| " (#{words})" }
      case outlook.kind
      when "planned"
        why ? "Not in the shop yet: planned. The scheduled run goes on by itself#{why}" : "Not in the shop yet: planned. The scheduled run creates it as a draft by itself"
      when "waits" then "Not in the shop: ready, and it waits for you#{why}"
      when "joined" then "Not in the shop as a product of its own: joined into another product of the shop"
      when "failed" then "Not in the shop: the preparation failed"
      else "Not in the shop: #{OUTLOOK_WORDS.fetch(outlook.kind).downcase_first}#{why}"
      end
    end
  end
end
