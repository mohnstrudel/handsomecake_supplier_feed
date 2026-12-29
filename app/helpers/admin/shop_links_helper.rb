module Admin
  # How a list says whether a listing is in the shop (Admin::ShopLinks): one
  # sentence, the mark's tooltip and its text for screen readers; and the
  # word in sight beside the mark (#77, PR 3). Of a prepared product that is
  # not in the shop both say what happens next (Admin::ShopOutlook, #158),
  # where they are handed the outlook.
  module ShopLinksHelper
    # The shop's status of a product, as the shop states it.
    STATUS_WORDS = { "ACTIVE" => "Active", "DRAFT" => "Draft", "ARCHIVED" => "Archived", "UNLISTED" => "Unlisted" }.freeze

    # The ring before the word (#171; admin/shared/_shop_mark), by the state
    # #shop_state gives: its tone, and the sign in it. The tone says who is
    # next: green, it is in the shop; blue, the app goes on by itself;
    # yellow, a person; red, excluded, failed or gone; grey, nothing happens now.
    # The sign tells the states of a tone apart. The two rings without one,
    # "Not prepared" and "Not in shop", say that nothing was done about the shop.
    MARKS = {
      "active" => [ :success, :check ], "draft" => [ :success, :dot ], "unread" => [ :success, :question ],
      "planned" => [ :info, :clock ], "preparing" => [ :info, :dots ],
      "waits" => [ :turn, :play ], "review" => [ :turn, :bang ],
      "failed" => [ :error, :bang ], "excluded" => [ :error, :cross ], "gone" => [ :error, :slash ],
      "archived" => [ :rest, :minus ], "unlisted" => [ :rest, :link ], "paused" => [ :rest, :pause ], "joined" => [ :rest, :arrow ], "not_prepared" => [ :rest, nil ], "none" => [ :rest, nil ]
    }.freeze
    # The signs, drawn in the 24 units of the ring: our own drawing, inline.
    SIGNS = {
      check: %(<path d="M8.6 12.3l2.3 2.3 4.5-5"/>),
      dot: %(<circle cx="12" cy="12" r="2.3" fill="currentColor" stroke="none"/>),
      question: %(<path d="M9.9 9.9a2.2 2.2 0 1 1 3.4 1.9c-.8.5-1.3.9-1.3 1.7"/><circle cx="12" cy="16.3" r="1.2" fill="currentColor" stroke="none"/>),
      clock: %(<path d="M12 8.2V12l2.5 1.6"/>),
      dots: %(<circle cx="8.7" cy="12" r="1.2" fill="currentColor" stroke="none"/><circle cx="12" cy="12" r="1.2" fill="currentColor" stroke="none"/><circle cx="15.3" cy="12" r="1.2" fill="currentColor" stroke="none"/>),
      play: %(<path d="M10.4 8.9l4.8 3.1-4.8 3.1z" fill="currentColor" stroke="none"/>),
      bang: %(<path d="M12 7.9v4.5"/><circle cx="12" cy="15.8" r="1.3" fill="currentColor" stroke="none"/>),
      cross: %(<path d="M9.4 9.4l5.2 5.2M14.6 9.4l-5.2 5.2"/>),
      slash: %(<path d="M9.2 14.8l5.6-5.6"/>),
      minus: %(<path d="M8.7 12h6.6"/>),
      link: %(<rect x="7.9" y="9.1" width="8.2" height="5.8" rx="2.9"/>),
      pause: %(<path d="M10.1 9v6M13.9 9v6"/>),
      arrow: %(<path d="M8.4 12h7M12.8 9.3l2.7 2.7-2.7 2.7"/>)
    }.transform_values(&:html_safe).freeze
    # Literal, so that Tailwind finds them. Yellow is the ring's face; its edges and its sign are ink.
    MARK_TONES = { success: "text-success-ink", info: "text-info-ink", turn: "text-ink", error: "text-error-ink", rest: "text-line-strong" }.freeze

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

      origin = entry.created? ? "created by the app" : "the shop had it before"
      return "No longer in the shop: not found when last read, #{shop_read(entry)}, #{origin}" if entry.gone?
      return outlook ? outlook_text(outlook) : "Not in the shop" unless entry.in_shop?

      "In the shop: #{entry.status ? "#{entry.status.downcase}, read #{shop_read(entry)}" : "status not read yet"}, #{origin}"
    end

    # Which state the mark and the word show (MARKS): the shop's status of a
    # product that is in the shop, "unread" while no push has read it or for a
    # status the app has no word for; "gone" of one the shop no longer has;
    # otherwise what happens next. The supplier catalog's tabs count the same
    # states (Admin::ShopStates).
    def shop_state(entry, outlook = nil)
      return "not_prepared" unless entry.prepared?
      return "gone" if entry.gone?
      return outlook ? outlook.kind : "none" unless entry.in_shop?

      STATUS_WORDS.key?(entry.status) ? entry.status.downcase : "unread"
    end

    # The supplier catalog's word: "Active", "Draft", "Archived", "Unlisted", "In shop"
    # while no push has read the status, "No longer in the shop", "Not prepared", and for a prepared
    # product that is not in the shop what happens next (OUTLOOK_WORDS).
    def shop_word(entry, outlook = nil)
      return "Not prepared" unless entry.prepared?
      return "No longer in the shop" if entry.gone?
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
    # is excluded stands under "Open" in the same row, and not here again; and
    # a product the shop no longer has is all there is to say of it.
    def prepared_shop_words(entry, open:, verdict:, outlook: nil)
      return [ shop_word(entry) ] if entry.gone?

      first = entry.in_shop? && entry.status.nil? ? "In shop, status not read" : shop_word(entry, outlook)
      said = outlook&.code == "dry_run_blocked"
      why = shop_why(outlook) unless outlook&.kind == "excluded"
      [ first, why, ("Something open" if open && entry.in_shop?), (DRY_RUN_WORDS[verdict] unless said) ].compact
    end

    private

    def shop_read(entry) = entry.read_at.utc.strftime("%-d %b %Y %H:%M UTC")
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
