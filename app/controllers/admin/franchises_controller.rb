module Admin
  # The shop's franchises as the import knows them. A franchise a model
  # proposed holds its products back until a person confirms it, renames it
  # or says it is one the shop already has under another name.
  #
  # No request of this controller contacts the shop. "Confirm", and "Create
  # … in <the shop>" for a franchise confirmed before, ask for the
  # franchise's entry in the shop (#115; owner, 2026-12-23: "nach dem
  # Confirm soll ein Push an Shopify erfolgen"): a row of franchise_pushes
  # that names the franchise, the person and the domain the button carried,
  # and FranchisePushJob, which checks everything again before it sends
  # anything. Only where pushes from the admin interface are released
  # (SHOPIFY_ADMIN_PUSH_ENABLED) and Shopify is configured; otherwise
  # "Confirm" changes the app's directory as before and says what is left
  # to do in Shopify.
  #
  # While an attempt is under way, the franchise stays what the button
  # named: a rename and a merge are refused until the row shows what came
  # of it, under the franchise's row lock, which the request for an entry
  # takes too. "It is …" (same) and "Forget the link" (unlink) change the
  # app's directory only.
  class FranchisesController < BaseController
    CATEGORY_NEEDED = "Not %s. Choose the category the shop files \"%s\" under: its products get their category and product type from it.".freeze
    NO_ENTRY = "The shop has no entry for it yet, and its products are not pushed until it has".freeze
    BY_HAND = "Create the entry in Shopify (Content, Metaobjects), then open a product's page and press \"Read the shop's entries again\".".freeze
    NOT_READ = "The app has not read the shop's entries yet, so it does not know whether the shop has one for it.".freeze
    # The page was loaded before the app could create entries: its plain
    # "Confirm" named no shop.
    NO_SHOP_NAMED = "the button you pressed did not name the shop, because the page was loaded before the app could create entries. The row now has the button that does".freeze
    OTHER_SHOP = "the button named the shop %s, and the app is connected to %s now. Look at the row again".freeze
    OTHER_NAME = "the button named \"%s\", and the franchise is called \"%s\" now. Look at the row again".freeze
    OTHER_ENTRIES = "the shop's similar entries are not the ones the row named when the page was loaded. Look at the row again".freeze
    NO_LIST = "The app does not know the shop's list of franchises right now. Open a product's page and press \"Read the shop's entries again\", then try again.".freeze
    UNDER_WAY = "Its entry is being created already: the row shows what comes of it.".freeze
    BUSY = "The entry of \"%s\" is being created in the shop right now. Wait until its row shows what came of it, then %s.".freeze

    STANDING_NEEDED = "Not %s. Choose main or side for \"%s\", then press the button again.".freeze
    NOT_SORTED = "Nothing was saved. Choose main or side for %s, then save again.".freeze
    # The form did not say what the page had shown for a row: without it a
    # save cannot tell a person's change from an old page.
    STALE_FORM = "Nothing was saved: this page was loaded before the form could tell what you changed. Load the page again, choose main or side, then save.".freeze
    NOTHING_TO_SORT = "Nothing was saved: the form named no franchise. Load the page again, choose main or side, then save.".freeze

    before_action :set_franchise, except: %i[index sort]

    rescue_from ActiveRecord::RecordInvalid do |error|
      redirect_to admin_franchises_path, alert: error.record.errors.full_messages.to_sentence
    end

    def index
      @list = Admin::FranchiseList.new
    end

    # A new name, or (the form of the column "Category") the category a
    # person files the franchise under.
    def update
      values = params[:franchise].is_a?(ActionController::Parameters) ? params[:franchise] : {}
      return categorise(values[:category]) if values.key?(:category) && !values.key?(:name)

      busy = unless_under_way(@franchise) { directory.rename(@franchise, name: values[:name], official_name: values[:official_name]) }
      return back(alert: format(BUSY, busy.name, "rename it")) if busy

      done("Renamed to \"#{@franchise.name}\".", @franchise)
    end

    # Main or side for the franchises of the table, in one save (#121): a
    # person's word per franchise, kept with who and when. The form sends,
    # beside each choice, what the page showed for the row (`shown`): a row
    # the person left alone is not written, so a page loaded earlier never
    # puts back what another person changed since; a row nobody had sorted
    # is written with its preselected proposal, as the page says, unless
    # somebody sorted it otherwise meanwhile (Franchises::Directory#sort).
    # All or nothing. It changes the app's directory only: nothing is run,
    # queued or sent, and no product's state changes.
    def sort
      values = numbered(:standing)
      return back(alert: NOTHING_TO_SORT) if values.empty?

      unknown = values.reject { |_id, value| Imports::Standing::VALUES.include?(value) }.keys
      if unknown.any?
        names = Franchise.where(id: unknown).order(:name).pluck(:name).map { |name| "\"#{name}\"" }.to_sentence.presence || "every franchise"
        return back(alert: format(NOT_SORTED, names))
      end
      shown = numbered(:shown)
      return back(alert: STALE_FORM) unless (values.keys - shown.keys).empty? && shown.values.all? { |value| value.blank? || Imports::Standing::VALUES.include?(value) }

      sorting = directory.sort(values, shown: shown, by: current_admin.email)
      EventLog.info("franchise.sorted", admin: current_admin.id, franchises: values.size, changed: sorting.changed.size, kept: sorting.kept.size)
      back(notice: sorted_message(sorting))
    end

    # A person vouches for the franchise and files it under a category
    # (#115), and where the app may, its entry in the shop is asked for.
    # The franchise is confirmed with this request, as before, so that its
    # products leave the review at once; the entry follows in the job, and
    # the message says which of the two happened.
    def confirm
      row = list.find(@franchise)
      category = text_param(:category)
      return back(alert: format(CATEGORY_NEEDED, "confirmed", @franchise.name)) if category_missing?(row, category)

      # Main or side with the same button (#121). A page loaded before the
      # button asked for it names none: the franchise stays "not sorted".
      standing = text_param(:standing)
      return back(alert: format(STANDING_NEEDED, "confirmed", @franchise.name)) if standing && Imports::Standing::VALUES.exclude?(standing)

      Franchise.transaction do
        directory.set_category(@franchise, category, by: current_admin.email, categories: list.categories) if category
        directory.set_standing(@franchise, standing, by: current_admin.email) if standing
        directory.confirm(@franchise)
      end
      filed = " and filed under \"#{@franchise.category}\"" if @franchise.category.present?
      sorted = @franchise.sorted? ? ", as a #{@franchise.standing} franchise" : ""
      done("\"#{@franchise.name}\" is confirmed in the app#{filed}#{sorted}. #{row.in_shop? ? in_the_shop(row) : ask_for_entry(row)}", @franchise)
    end

    # The entry of a franchise that was confirmed before and has none in
    # the shop: the same request as "Confirm" makes, and nothing else.
    def entry
      row = list.find(@franchise)
      category = text_param(:category)
      return back(alert: "\"#{@franchise.name}\" is not confirmed: confirm it first.") unless @franchise.confirmed?
      return back(alert: "\"#{@franchise.name}\" is linked to an entry the shop no longer shows. If that entry was deleted in Shopify, press \"Forget the link\" in its row first.") if row.gone
      return back(notice: "\"#{@franchise.name}\" has its entry in the shop already.") if row.in_shop?

      refusal = entry_refusal(row) and return back(alert: "Not created: #{refusal}. #{BY_HAND if list.not_creating}".squish)
      return back(alert: format(CATEGORY_NEEDED, "created", @franchise.name)) if category_missing?(row, category)

      directory.set_category(@franchise, category, by: current_admin.email, categories: list.categories) if category
      refusal = queue_entry(row)
      return back(alert: refusal == UNDER_WAY ? UNDER_WAY : "Not created: #{refusal}.") if refusal

      back(notice: "Creating the entry \"#{@franchise.name}\" in #{list.domain}… The row shows what comes of it.")
    end

    # A person says which entry of the shop the franchise is: one the row
    # names, under a spelling of the franchise or with a similar name.
    # Nothing is sent to the shop. Where the entry belongs to another
    # franchise of the list, this one becomes a spelling of that one (what
    # "is the same as …" does); otherwise it is linked to the entry, as a
    # reading of the shop's entries links an entry of the franchise's name.
    def same
      row = list.find(@franchise)
      return back(notice: "\"#{@franchise.name}\" has its entry in the shop already.") if row.in_shop?

      found = row.candidates.detect { |candidate| candidate["id"] == text_param(:entry_id) }
      return back(alert: "The row of \"#{@franchise.name}\" no longer names that entry of the shop. Look at the row again.") unless found

      type = list.franchise_type or return back(alert: NO_LIST)

      other = Franchise.where(shopify_metaobject_id: found["id"]).where.not(id: @franchise.id).first || directory.find(found["name"])
      other && other != @franchise ? join(other, found) : link(found, type)
    end

    # A person says the entry the franchise is linked to is gone from the
    # shop: the latest reading does not have it. The franchise is without
    # an entry again, and its row offers what it offers for one.
    def unlink
      row = list.find(@franchise)
      return back(alert: "The latest reading of the shop has the entry of \"#{@franchise.name}\": there is no link to forget.") unless row.gone

      busy = unless_under_way(@franchise) { directory.unlink_entry(@franchise) }
      return back(alert: format(BUSY, busy.name, "try again")) if busy

      EventLog.info("franchise.entry_unlinked", admin: current_admin.id, franchise: @franchise.id)
      done("\"#{@franchise.name}\" is no longer linked to an entry of the shop. Nothing was sent to the shop.", @franchise)
    end

    def merge
      target = Franchise.find_by(id: params[:target_id])
      return redirect_to(admin_franchises_path, alert: "Choose the franchise it belongs to.") if target.nil? || target == @franchise

      join(target)
    end

    private

    def categorise(category)
      changed = directory.set_category(@franchise, category, by: current_admin.email, categories: list.categories)
      message = changed ? "\"#{@franchise.name}\" is filed under \"#{@franchise.category}\"" : "\"#{@franchise.name}\" was filed under \"#{@franchise.category}\" already"
      done("#{message}. A product gets it where the shop's own products of the franchise do not say another; a dry run shows it.", @franchise)
    end

    # { "12" => "main" }: the values of a form field that carries one per franchise.
    def numbered(name)
      params[name].is_a?(ActionController::Parameters) ? params[name].to_unsafe_h.select { |id, value| id.to_s.match?(/\A\d+\z/) && value.is_a?(String) } : {}
    end

    # What a save of the sorting says: how the directory stands now, and
    # what is left to sort.
    def sorted_message(sorting)
      counts = Franchise.group(:standing).count
      stands = "#{pluralize_franchises(counts['main'].to_i)} main, #{counts['side'].to_i} side"
      left = counts[nil].to_i
      rest = left.positive? ? " #{pluralize_franchises(left)} not sorted yet: #{left == 1 ? 'it counts' : 'they count'} as side until you sort #{left == 1 ? 'it' : 'them'}." : ""
      kept = sorting.kept.sort_by(&:name).map { |franchise| "\"#{franchise.name}\" (#{franchise.standing})" }.to_sentence
      rest += " Somebody else sorted #{kept} while this page was open: #{sorting.kept.one? ? 'it was' : 'they were'} left as #{sorting.kept.one? ? 'it is' : 'they are'}. Change #{sorting.kept.one? ? 'it' : 'them'} now if you mean to." if sorting.kept.any?
      return "Nothing was changed: the sorting is as it was (#{stands}).#{rest}" if sorting.changed.empty?

      "Saved the sorting of #{pluralize_franchises(sorting.changed.size)}. Now: #{stands}.#{rest}"
    end

    def pluralize_franchises(count) = "#{count} #{count == 1 ? 'franchise' : 'franchises'}"

    # What is known of the entry of a franchise that has one: a sentence
    # that claims nothing the latest reading does not show.
    def in_the_shop(row)
      row.entry ? "The shop has the entry \"#{row.entry.name}\" for it." : "It is linked to an entry of the shop (#{row.franchise.shopify_metaobject_id})."
    end

    # A category is asked for wherever the shop's categories are known and
    # neither the shop's products nor a person named one.
    def category_missing?(row, category) = category.nil? && row.category.nil? && list.categories.any?

    # The franchise becomes a spelling of another one of the list. entry:
    # the shop's entry a person said it is, which is that franchise's.
    def join(target, entry = nil)
      name = @franchise.name
      standings = [ @franchise.standing, target.standing ]
      busy = unless_under_way(@franchise, target) { directory.merge(@franchise, into: target) }
      return back(alert: format(BUSY, busy.name, "merge them")) if busy

      of_entry = ", which has the shop's entry \"#{entry['name']}\". Nothing was sent to the shop" if entry
      done("\"#{name}\" is now a spelling of \"#{target.name}\"#{of_entry}.#{merged_standing(name, target, *standings)}", target)
    end

    # Main or side after a merge (#121), where the two franchises did not
    # agree: which word holds, and where to change it. The remaining
    # franchise keeps its own; where nobody had sorted it, it takes the
    # merged one's (Franchises::Directory#merge).
    def merged_standing(name, target, merged, remaining)
      return "" if merged.blank? || merged == remaining
      return " \"#{target.name}\" was not sorted and is a #{merged} franchise now, as \"#{name}\" was." if remaining.blank?

      " \"#{target.name}\" stays a #{remaining} franchise: \"#{name}\" was sorted as #{merged}, and its products count as #{remaining} now. " \
        "Change that in the column \"Main or side\" if you mean otherwise."
    end

    # The franchise is the shop's entry a person named: linked, and
    # confirmed by that word, as a franchise the shop has is.
    def link(entry, type)
      busy = unless_under_way(@franchise) do
        directory.confirm(@franchise) unless @franchise.confirmed?
        directory.link_entry(@franchise, id: entry["id"], name: entry["name"], handle: entry["handle"], type: type)
      end
      return back(alert: format(BUSY, busy.name, "try again")) if busy

      EventLog.info("franchise.entry_linked", admin: current_admin.id, franchise: @franchise.id, entry: entry["id"])
      done("\"#{@franchise.name}\" is linked to the shop's entry \"#{entry['name']}\". Nothing was sent to the shop.", @franchise)
    end

    # Runs the block under the row locks of the franchises, unless an
    # attempt to create the entry of one of them is under way: that one is
    # returned then, and nothing was changed. The request for an entry
    # takes the same lock (queue_entry), so that a franchise is never
    # renamed or merged between the click and the job.
    def unless_under_way(*franchises)
      Franchise.transaction do
        franchises.sort_by(&:id).each(&:lock!)
        busy = franchises.detect { |franchise| FranchisePush.under_way?(franchise) }
        yield unless busy
        busy
      end
    end

    # Why no entry is asked for now, as a clause without its full stop; nil
    # where one is. What the button carried is what the row shows now: the
    # shop, the franchise's name and the similar entries it named.
    def entry_refusal(row)
      return list.not_creating unless list.creates?

      shop = text_param(:shop) or return NO_SHOP_NAMED
      return format(OTHER_SHOP, shop, list.domain) unless shop == list.domain
      return format(OTHER_NAME, text_param(:name), @franchise.name) unless text_param(:name) == @franchise.name

      OTHER_ENTRIES unless text_param(:seen) == row.seen
    end

    # What "Confirm" says of the shop's entry: asked for, or why not.
    def ask_for_entry(row)
      refusal = entry_refusal(row)
      if refusal
        # Without a reading the app does not know what the shop has, and says so.
        return "#{list.read? ? "#{NO_ENTRY}." : NOT_READ} The app creates none now: #{refusal}. #{BY_HAND if list.read? && list.not_creating}".squish
      end

      refusal = queue_entry(row)
      return "Creating its entry in #{list.domain}… The row shows what comes of it." unless refusal

      refusal == UNDER_WAY ? UNDER_WAY : "The app creates no entry now: #{refusal}."
    end

    # The request and its job: one open request per franchise, so that a
    # double click asks once. Under the franchise's row lock, where its
    # name is compared with the button's once more: a rename waits for this
    # request or was there before it. Returns nil where the job was
    # queued, else why not.
    def queue_entry(row)
      named = text_param(:name)
      push = Franchise.transaction do
        @franchise.lock!
        next if @franchise.name != named

        FranchisePush.close_stale!(@franchise)
        FranchisePush.create!(franchise: @franchise, franchise_name: @franchise.name, requested_by: current_admin.email, shop_domain: list.domain,
                              shown_ids: row.similar.map { |found| found["id"] })
      end
      return format(OTHER_NAME, named, @franchise.name) unless push

      FranchisePushJob.perform_later(push.id)
      EventLog.info("franchise.entry_requested", admin: current_admin.id, franchise: @franchise.id, push: push.id)
      nil
    rescue ActiveRecord::RecordNotUnique
      UNDER_WAY
    end

    def back(**flash) = redirect_to(admin_franchises_path, **flash)

    def list = @list ||= Admin::FranchiseList.new

    def set_franchise
      @franchise = Franchise.find(params[:id])
    end

    def directory = Franchises::Directory.new

    # The products of the franchise stand differently now. Their titles
    # follow with their next preparation: nothing is run from here.
    def done(message, franchise)
      products = PreparedProduct.where(franchise_id: franchise.id).to_a
      products.each { |prepared| Imports::State.refresh!(prepared) }
      EventLog.info("franchise.changed", admin: current_admin.id, franchise: franchise.id, products: products.size)
      suffix = products.any? ? " #{products.size} prepared product(s) updated; a changed name reaches their titles with the next preparation." : ""
      redirect_to admin_franchises_path, notice: "#{message}#{suffix}"
    end
  end
end
