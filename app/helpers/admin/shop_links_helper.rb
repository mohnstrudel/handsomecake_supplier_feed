module Admin
  # How a list says whether a listing is in the shop (Admin::ShopLinks): one
  # sentence, the mark's tooltip and its text for screen readers; and the
  # word in sight beside the mark (#77, PR 3).
  module ShopLinksHelper
    # The shop's status of a product, as the shop states it.
    STATUS_WORDS = { "ACTIVE" => "Active", "DRAFT" => "Draft", "ARCHIVED" => "Archived" }.freeze

    # What the latest dry run of a prepared product says (Admin::ShopLinks::DRY_RUNS), in the words of the filter "Shop".
    DRY_RUN_WORDS = {
      "would_create" => "Dry run: would create", "would_complete" => "Dry run: would add what is missing", "dry_run_blocked" => "Dry run: something in the way",
      "nothing_to_send" => "Dry run: nothing to send"
    }.freeze

    def shop_link_text(entry)
      return "Not in the shop: not prepared yet" unless entry.prepared?
      return "Not in the shop" unless entry.in_shop?

      status = entry.status ? "#{entry.status.downcase}, read #{entry.read_at.utc.strftime('%-d %b %Y %H:%M UTC')}" : "status not read yet"
      "In the shop: #{status}, #{entry.created? ? 'created by the app' : 'the shop had it before'}"
    end

    # The supplier catalog's word: "Active", "Draft", "Archived", "In shop"
    # while no push has read the status, "Not in shop" or "Not prepared".
    def shop_word(entry)
      return "Not prepared" unless entry.prepared?
      return "Not in shop" unless entry.in_shop?

      entry.status ? status_word(entry.status) : "In shop"
    end

    # Shop import's words for a prepared product, the first beside the mark:
    # the shop's status or "Not in shop"; "something open" where its latest
    # push left something open (Admin::ShopLinks.open_among); what its
    # latest dry run says (Admin::ShopLinks.dry_run_verdicts).
    def prepared_shop_words(entry, open:, verdict:)
      first = if !entry.in_shop? then "Not in shop"
      elsif entry.status then status_word(entry.status)
      else "In shop, status not read"
      end
      [ first, ("Something open" if open && entry.in_shop?), DRY_RUN_WORDS[verdict] ].compact
    end

    private

    def status_word(status) = STATUS_WORDS.fetch(status) { status.to_s.capitalize }
  end
end
