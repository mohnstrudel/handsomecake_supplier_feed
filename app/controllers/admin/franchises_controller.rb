module Admin
  # The shop's franchises as the import knows them. A franchise a model
  # proposed holds its products back until a person confirms it, renames it
  # or says it is one the shop already has under another name.
  #
  # No request of this controller contacts the shop. "Confirm", and "Create
  # in <the shop>" for a franchise confirmed before, ask for the franchise's
  # entry in the shop (#115; owner, 2026-12-23: "nach dem Confirm soll ein
  # Push an Shopify erfolgen"): a row of franchise_pushes that names the
  # franchise, the person and the domain the button carried, and
  # FranchisePushJob, which checks everything again before it sends
  # anything. Only where pushes from the admin interface are released
  # (SHOPIFY_ADMIN_PUSH_ENABLED) and Shopify is configured; otherwise
  # "Confirm" changes the app's directory as before and says what is left
  # to do in Shopify.
  class FranchisesController < BaseController
    CATEGORY_NEEDED = "Not %s. Choose the category the shop files \"%s\" under: its products get their category and product type from it.".freeze
    NO_ENTRY = "The shop has no entry for it yet, and its products are not pushed until it has".freeze
    BY_HAND = "Create the entry in Shopify (Content, Metaobjects), then read the shop's entries again on a product's page.".freeze
    NOT_READ = "Whether the shop has an entry for it is not known here: the shop's entries were not read yet.".freeze
    OTHER_SHOP = "The button named another shop than the one configured now (%s): look at the row again".freeze
    UNDER_WAY = "Its entry is being created already: the row shows what comes of it.".freeze
    # No more similar entries than a row can name are taken from a form.
    SHOWN_LIMIT = 50

    before_action :set_franchise, except: :index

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

      directory.rename(@franchise, name: values[:name], official_name: values[:official_name])
      done("Renamed to \"#{@franchise.name}\".", @franchise)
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

      Franchise.transaction do
        directory.set_category(@franchise, category, by: current_admin.email, categories: list.categories) if category
        directory.confirm(@franchise)
      end
      filed = " and filed under \"#{@franchise.category}\"" if @franchise.category.present?
      done("\"#{@franchise.name}\" is confirmed in the app#{filed}. #{row.in_shop? ? in_the_shop(row) : ask_for_entry}", @franchise)
    end

    # The entry of a franchise that was confirmed before and has none in
    # the shop: the same request as "Confirm" makes, and nothing else.
    def entry
      row = list.find(@franchise)
      category = text_param(:category)
      return back(alert: "\"#{@franchise.name}\" is not confirmed: confirm it first.") unless @franchise.confirmed?
      return back(notice: "\"#{@franchise.name}\" has its entry in the shop already.") if row.in_shop?

      refusal = entry_refusal and return back(alert: "Not created. #{refusal}. #{BY_HAND if list.not_creating}".squish)
      return back(alert: format(CATEGORY_NEEDED, "created", @franchise.name)) if category_missing?(row, category)

      directory.set_category(@franchise, category, by: current_admin.email, categories: list.categories) if category
      queue_entry ? back(notice: "Creating the entry of \"#{@franchise.name}\" in #{list.domain}… The row shows what comes of it.") : back(alert: UNDER_WAY)
    end

    def merge
      target = Franchise.find_by(id: params[:target_id])
      return redirect_to(admin_franchises_path, alert: "Choose the franchise it belongs to.") if target.nil? || target == @franchise

      name = @franchise.name
      directory.merge(@franchise, into: target)
      done("\"#{name}\" is now a spelling of \"#{target.name}\".", target)
    end

    private

    def categorise(category)
      changed = directory.set_category(@franchise, category, by: current_admin.email, categories: list.categories)
      message = changed ? "\"#{@franchise.name}\" is filed under \"#{@franchise.category}\"" : "\"#{@franchise.name}\" was filed under \"#{@franchise.category}\" already"
      done("#{message}. A product gets it where the shop's own products of the franchise do not say another; a dry run shows it.", @franchise)
    end

    # What is known of the entry of a franchise that has one: a sentence
    # that claims nothing the latest reading does not show.
    def in_the_shop(row)
      row.entry ? "The shop has the entry \"#{row.entry.name}\" for it." : "It is linked to an entry of the shop (#{row.franchise.shopify_metaobject_id})."
    end

    # A category is asked for wherever the shop's categories are known and
    # neither the shop's products nor a person named one.
    def category_missing?(row, category) = category.nil? && row.category.nil? && list.categories.any?

    # Why no entry is asked for now, as a sentence without its full stop;
    # nil where one is.
    def entry_refusal
      return list.not_creating unless list.creates?

      format(OTHER_SHOP, list.domain) unless text_param(:shop) == list.domain
    end

    # What "Confirm" says of the shop's entry: asked for, or why not.
    def ask_for_entry
      refusal = entry_refusal
      if refusal
        # Without a reading the app does not know what the shop has, and says so.
        return "#{list.read? ? "#{NO_ENTRY}." : NOT_READ} The app creates none: #{refusal}. #{BY_HAND if list.read? && list.not_creating}".squish
      end

      queue_entry ? "Creating its entry in #{list.domain}… The row shows what comes of it." : UNDER_WAY
    end

    # The request and its job: one open request per franchise, so that a
    # double click asks once. false where one is under way.
    def queue_entry
      FranchisePush.close_stale!(@franchise)
      push = FranchisePush.create!(franchise: @franchise, franchise_name: @franchise.name, requested_by: current_admin.email, shop_domain: list.domain, shown_ids: shown_ids)
      FranchisePushJob.perform_later(push.id)
      EventLog.info("franchise.entry_requested", admin: current_admin.id, franchise: @franchise.id, push: push.id)
      true
    rescue ActiveRecord::RecordNotUnique
      false
    end

    # The IDs of the shop's similar entries the row named beside the button.
    def shown_ids
      Array(params[:similar]).grep(String).map(&:strip).grep(Franchises::ShopEntry::ID).uniq.first(SHOWN_LIMIT)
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
