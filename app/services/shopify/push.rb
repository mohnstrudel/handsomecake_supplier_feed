module Shopify
  # Brings a prepared product into the shop, or says what that would send.
  #
  #   Shopify::Push.new(by: "anna@example.com").call(prepared)   # a dry run
  #
  # A dry run is the default and sends queries only. A write needs
  # `write: true` and a client that was built to write. Exactly three
  # places build one, each from Shopify::WriteConfirmation (who, which
  # products, which shop): the task bin/rails shopify:push and ShopPushJob,
  # which the confirmed admin action queues, each for a write a person
  # confirmed, and Imports::Automation::Writer, the scheduled run, for one
  # product on its own dry run: the creation of a new product as a draft in
  # the stages drafts and activate, a maintenance run of the stock,
  # with "Released in China" for goods that arrived (#168), where the owner
  # released it (IMPORT_AUTOMATION_STOCK, #30), one of the prices where the
  # owner released those too (IMPORT_AUTOMATION_PRICES), and the
  # activation of a draft it created itself in the stage activate (#29)
  # (docs/SHOPIFY.md, AGENTS.md).
  #
  # What happens, in this order:
  #
  # 0. The shop's references, where they are missing or too old for a plan
  #    (ProductPlan::MAX_AGE), are read again (Shopify::ReferenceReading),
  #    for every kind of run: with the run's client, queries only, once.
  #    Where they still are afterwards, the run ends there, blocked, and
  #    nothing else is read or sent: a maintenance run writes nothing either.
  #    may_read_references: what may keep it from reading them now (the
  #    scheduled run, which reads them once, before its dry runs).
  # 1. For a product it would create: the supplier's listings whose last
  #    reading is too old for the starting stock are read again, through
  #    the synchronisation (Shopify::ListingReading). The plan is built
  #    after it, from the database.
  #    supplier_reader: what reads them (the synchronisation); may_read:
  #    what may keep it from reading now (the scheduled run's limit).
  # 2. The plan. Whatever blocks it ends the push; nothing is sent. Where
  #    the listing was read again and the preparation is due again, that
  #    blocks too (preparation_due): a push prepares nothing. So do the
  #    lines of the letters (the step "version_lines") while they are due
  #    for a product that would be created.
  # 3. An entry the shop lacks and the import may create (a studio).
  #    may_create_entry: what may keep a write from creating it, asked right
  #    before the request (the scheduled run, which reads the shop's studios
  #    anew: Imports::Automation::Writer, #159), and told whether the
  #    write has sent a change already. A person's push has none.
  # 4. A product the shop does not have is created as a draft, with its
  #    variants, starting stock and metafields, and linked at once.
  # 5. What the shop's product then lacks is added (Shopify::Completion):
  #    images, translations, sales channels, the instalment plan, and for a
  #    product the shop already had whatever else is missing.
  #    And, where a person released them, the lines that say what its
  #    letters stand for are added behind the description the shop has, in
  #    every language it has one in (Shopify::ReleasedLines; owner,
  #    2026-12-23, #117): the one text of the shop a push writes anew, only
  #    on a dry run a person confirmed, and only as that dry run listed it.
  # 6. The product is read again. It is done when nothing is missing.
  #
  # Stock is written by the creating call and by nothing else, so a second
  # push can never add it again: by then the product is linked, and a linked
  # product is only completed.
  #
  # `replace_own_skus: true` lets a run replace a SKU the import wrote itself
  # (shop_pushes says which) where the plan now gives another. Without it,
  # and for every SKU a person set, the shop's SKU stays.
  #
  # `activate: true` makes the run an activation and nothing else: it sends
  # the status ACTIVE for a draft the import created, and only when the shop's
  # product is in every compared value what the plan says. It creates and
  # completes nothing; a draft that lacks something is pushed first.
  #
  # `maintain: true` makes the run a maintenance run (Shopify::Maintenance):
  # the stock the stock rule wants for the variants the import manages, for
  # a product the import created its price, cost and warehouse location, for
  # one whose stock a person took over "Released in China" once its goods
  # arrived (#168), and for a product of either origin the discounts a person
  # entered: the one way a run lowers a price, and the one price it writes of
  # a product the shop had. It creates and completes nothing either. supplier_reader: what reads the
  # supplier's listings again before a refill (the synchronisation).
  #
  # `values: false` keeps a maintenance run to the stock and "Released in
  # China": no price, cost or discount is asked for or sent, no other
  # warehouse location is written, and the note values_left says so. The scheduled run's maintenance runs are such runs
  # (Imports::Automation::Maintenances, #30); a person's run keeps the
  # default and is what it always was. `values: :by_itself` keeps a
  # maintenance run to the prices, the cost, the discounts and a warehouse
  # location a person set, and leaves the stock (Imports::Automation::Prices,
  # #30, part 2; Shopify::Maintenance::BY_ITSELF).
  #
  # Every push, dry runs included, is a row of shop_pushes with its steps.
  class Push
    include Maintenance

    # The ID a product has in a dry run, before it exists.
    NEW_PRODUCT = "(the new product)".freeze
    # A step the shop refused, or that broke. "skipped" is neither: the step
    # could not be taken (the instalment plan without a way into it), which
    # leaves the product incomplete and stops nothing else.
    FAILED = %w[refused failed].freeze
    ACTIVATE = "activate".freeze
    # What a confirmed dry run was, in words, by the run it was of.
    KINDS = { ACTIVATE => "an activation", Maintenance::MAINTAIN => "a maintenance run" }.freeze
    # Seconds between the readings of images the shop is still processing
    # after a write that sent some: a minute in all, then the push says so.
    IMAGE_WAITS = [ 2, 3, 5, 10, 20, 20 ].freeze
    UNCONFIRMED_LINES = "The released lines of the letters are not added by this run: only a push a person confirmed on its dry run, on the product's page, adds them.".freeze

    def initialize(by:, client: Client.new, seal: Seal::Client.new, write: false, replace_own_skus: false, activate: false, maintain: false,
                   now: -> { Time.current }, sleeper: Http::Client.default_sleeper, supplier_reader: Maintenance.method(:read_listings), may_read: nil,
                   may_read_references: nil, may_create_entry: nil, values: true)
      @by = by.to_s.strip.presence or raise ArgumentError, "A push needs a name."
      raise ReadOnlyError, "A write needs a client that was built to write. Nothing was sent." if write && client.read_only?
      raise ArgumentError, "A run activates a draft or replaces SKUs, not both." if activate && replace_own_skus
      raise ArgumentError, "Only a maintenance run is told which values it writes." if [ BY_ITSELF, ENDS_ALONE ].include?(values) && !maintain
      raise ArgumentError, "A maintenance run neither activates a draft nor replaces SKUs." if maintain && (activate || replace_own_skus)

      @client = client
      @seal = seal
      @write = write
      @replace_own_skus = replace_own_skus
      @activate = activate
      @maintain = maintain
      @values = values
      @supplier_reader = supplier_reader
      @may_read = may_read
      @may_read_references = may_read_references
      @may_create_entry = may_create_entry
      @now = now
      @sleeper = sleeper
    end

    # Returns the ShopPush that records what happened.
    #
    # confirms: the dry run a person confirmed in the admin interface, or
    # the scheduled run's own dry run its write rests on. The push then goes
    # ahead only while that preview still holds (Shopify::Preview, for the
    # push's name), checked under the product's lock, so that no decision or
    # run can come between the check and the write.
    def call(prepared, confirms: nil)
      Imports::Lock.with_prepared_product(prepared) do |acquired|
        raise Imports::Busy, "The product is being worked on right now. Try again in a moment." unless acquired

        @confirms = confirms
        run(PreparedProduct.includes(:franchise, :variants, :shop_product, images: :product_image).find(prepared.id))
      end
    end

    private

    def run(prepared)
      @prepared = prepared
      # What a stock entry written during the run and the run's row share.
      @run_id = SecureRandom.uuid
      @steps = []
      @problems = []
      @matches = @digest = @shop_status = nil
      @creation_mapped = false
      @finished = nil
      @sent_stock = nil
      # Whether a request that changes the shop went out, whatever came of it.
      @sent = false
      @reading = @references_reading = nil
      @lines = nil
      # What the shop has is read once for the plans of one run, and by every
      # run anew: a write does not rest on the reading of its dry run (#104).
      @existing = nil
      note("stock_left", STOCK_LEFT_DETAIL) if @maintain && by_itself?
      if @confirms && (refusal = Preview.refusal(@confirms, @prepared, now: @now.call, by: @by) || other_kind)
        blocker("preview_outdated", refusal)
        return finish("blocked", nil)
      end

      read_references
      return unread_references if @references_reading && ReferenceReading.due?(now: @now.call)

      read_listings_for_stock
      plan = build_plan
      @action = kind_of(plan)
      @matches = plan.matches
      @digest = plan.digest
      unread_products(plan)
      blocker("preview_outdated", Preview::CHANGED) if @confirms && Preview.changed?(@confirms, plan)
      return stopped(plan) if blocked?

      check_scopes(plan)
      # Lowering the stock and the owner's own units need no plan that is ready.
      return maintenance(plan) if @maintain

      check_preparation(plan)
      return stopped(plan) if plan.blocked? || blocked?
      return activation(plan) if @activate

      read_released_lines(plan)
      return stopped(plan) if blocked?

      plan = create_entries(plan) if plan.creates.any?
      return finish(failed? ? "failed" : "blocked", plan) if failed? || plan.blocked? || blocked?

      plan = create_product(plan) if plan.target.nil?
      return finish("failed", plan) if failed?

      # In a dry run of a new product there is no product yet: what follows
      # is worked out against the product the creating call would leave.
      target = plan.target ? plan : plan.with(target: { "id" => NEW_PRODUCT, "origin" => "created", "basis" => nil, "title" => plan.product["title"] })
      completion = Completion.call(target, state_of(plan), references: references, own_skus: own_skus(plan))
      @problems.concat(completion.problems)
      check_images_reviewed(plan, completion)
      return finish("blocked", plan) if completion.blocked? || blocked?

      apply(completion)
      finish(@write ? verified : "planned", plan)
    rescue Shopify::Error => e
      # The shop could not be asked. What was written before stays recorded.
      step("shop", "failed", errors: [ { "message" => e.message } ])
      finish(@write ? "failed" : "blocked", plan)
    rescue StandardError => e
      # Whatever broke: the steps that were sent before it are not lost.
      step("push", "failed", errors: [ { "message" => "#{e.class}: #{e.message}".truncate(300) } ])
      finish(@write ? "failed" : "blocked", plan)
      raise
    rescue SignalException => e
      # Heroku stops a dyno with SIGTERM, a person with Ctrl-C: what was
      # sent so far is recorded, once, and the signal goes on. What the
      # request that was under way did is not known.
      unless @finished
        step("push", "failed", errors: [ { "message" => "The run was stopped by a signal (#{e.class}): what the request under way did is not known." } ])
        finish(@write ? "failed" : "blocked", plan)
      end
      raise
    end

    def references = Shopify::References.latest

    # A write does what the dry run it confirms did: a push, an activation or
    # a maintenance run.
    def other_kind
      mine = (ACTIVATE if @activate) || (Maintenance::MAINTAIN if @maintain)
      theirs = @confirms.action if KINDS.key?(@confirms.action)
      return if mine == theirs

      this = [ mine, theirs ].include?(Maintenance::MAINTAIN) ? KINDS.fetch(mine, "a push") : "the other"
      "The preview was of #{KINDS.fetch(theirs, 'a push')}, and this is #{this}: read the shop again."
    end

    # The SKUs this run may replace: none, unless the operator asked for it.
    def own_skus(plan) = @replace_own_skus && plan.target ? ShopPush.skus_sent_to(plan.target["id"]) : []
    def blocked? = @problems.any?(&:blocks)
    def failed? = @steps.any? { |entry| FAILED.include?(entry["status"]) }
    def blocker(code, detail) = @problems << ProductPlan::Problem.new(code: code, detail: detail, blocks: true)
    def note(code, detail) = @problems << ProductPlan::Problem.new(code: code, detail: detail, blocks: false)

    def kind_of(plan) = (ACTIVATE if @activate) || (Maintenance::MAINTAIN if @maintain) || plan.action

    # existing: what asks the shop for products it has already (nil: it is not asked).
    # One reader for one run (#run), and with it one reading of the shop's products.
    def build_plan(existing: (@existing ||= ExistingProducts.new(client: @client)))
      @prepared.reload
      ProductPlan.call(
        @prepared, references: references, existing: existing, now: @now.call, readings: @reading&.told || {}, reference_reading: @references_reading&.sentence
      )
    end

    # --- the shop's references -----------------------------------------------------

    # References that are missing, or too old for a plan, are read again
    # first, before anything else is read or planned (owner, 2026-12-11):
    # once in a run, with the run's client, which sends queries only for
    # it, and outside a database transaction. It takes no lock of its own:
    # where another run stores a reading at that moment, its rows wait for
    # that one transaction, which writes rows and sends nothing. What the
    # reading sets off (the shop's franchises in the directory, the
    # products that waited for one looked at again) may include this
    # product: it is loaded again afterwards, and the plan is built from
    # what the reading left.
    def read_references
      now = @now.call
      return unless ReferenceReading.due?(now: now)

      reading = @references_reading = ReferenceReading.new(client: @client, now: now, may_read: @may_read_references).call
      step(ReferenceReading::STEP, reading.read? ? "ok" : "skipped", operation: ReferenceReading::OPERATION, errors: reading.errors, about: reading.about)
      EventLog.public_send(
        reading.error ? :warn : :info, "shopify.references_read",
        prepared_product: @prepared.id, outcome: reading.code, rows: reading.counts.values.sum, counts: reading.counts.presence,
        franchises_linked: reading.sync&.franchises&.linked, products_refreshed: reading.sync&.products_refreshed, error: reading.error&.class&.name
      )
      @prepared.reload
    end

    # References that are still missing or too old after the run set out to
    # read them block every kind of run, a maintenance run too: nothing else
    # is read, and nothing is sent. The plan is built from the database
    # alone, without asking the shop again, so that it says what else
    # stands in the way.
    def unread_references
      plan = build_plan(existing: nil)
      @action = kind_of(plan)
      @digest = plan.digest
      finish("blocked", plan)
    end

    # A reading of the shop's products that was not complete is a step of
    # the run, as the other readings are (ShopPush::READINGS): a maintenance
    # run goes on without it and records no blocker of the plan, and the
    # scheduled run tells from the step that it need not read them again
    # (ShopPush#shop_not_read?).
    def unread_products(plan)
      unread = plan.blockers.detect { |problem| problem.code == "shop_not_read" } or return

      step(Catalogue::STEP, "skipped", operation: Catalogue::OPERATION, errors: [ { "message" => unread.detail } ])
    end

    # --- the supplier's listings ---------------------------------------------------

    # A run that would create the product reads the listings again whose
    # reading is too old to decide the starting stock (owner, 2026-12-11),
    # before the plan is built and outside a transaction. Not for a product
    # the shop has, whose stock only a maintenance run writes, nor for one
    # that cannot be planned at all (held, excluded, not ready): a reading
    # would change nothing for it until a person acted.
    def read_listings_for_stock
      return if @activate || @maintain || @prepared.shop_product || !ProductPlan.plannable?(@prepared)

      reading = ListingReading.new(reader: @supplier_reader, now: @now.call, may_read: @may_read).call(@prepared)
      return if reading.none?

      @reading = reading
      step(ListingReading::STEP, reading.all_read? ? "ok" : "skipped", operation: ListingReading::OPERATION, variables: { "listings" => reading.listings },
                                                                         errors: reading.errors, about: reading.about)
      EventLog.info(
        "shopify.listings_read", prepared_product: @prepared.id, listings: reading.listings.size, asked: reading.asked.size, read: reading.read.size,
                                 outcomes: reading.tally, sync_runs: reading.runs.map(&:id)
      )
    end

    # A listing that was read again may have changed in what the
    # preparation made of it. A push prepares nothing and asks no model:
    # where a step is due again it says so and creates nothing.
    #
    # Nor is a product created while the lines of its letters are due
    # (#117), whether or not a listing was read: they are sent with the
    # description of the creating write, and a product the shop has is
    # completed, never written again (Imports::Pipeline::CREATED_WITH).
    # Nor while the content review is due again (#120): the product's
    # images are sent with the creating write, and none is sent that the
    # review has to look at again.
    def check_preparation(plan)
      pipeline = Imports::Pipeline.new(@prepared, now: @now.call)
      # The optional steps are not waited for: without them the shop gets
      # what the supplier states (the image order: the supplier's order).
      if @reading&.read&.any? && (due = pipeline.due_step(required_only: true))
        blocker(
          "preparation_due",
          "The supplier's listing was read again for the starting stock, and the preparation is due again (step \"#{due}\"): what would be created may no longer " \
          "be what the listing says. Prepare the product again (\"Prepare again\"), then read the shop again."
        )
      elsif plan.target.nil? && (due = pipeline.due_for_creation)
        due == Imports::Pipeline::REVIEW ? review_due : step_due(due, "what it writes is sent with the write that creates the product, and nothing adds it afterwards.")
      end
    end

    # A product the shop has without an image gets the images from a push:
    # none that the content review has to look at again (#120). Where the
    # shop has images none is sent, and the push goes on.
    def check_images_reviewed(plan, completion)
      return if plan.target.nil? || completion.additions.none? { |addition| addition.field == "media" }

      review_due if Imports::Pipeline.new(@prepared, now: @now.call).due?(Imports::Pipeline::REVIEW)
    end

    def review_due
      step_due(
        Imports::Pipeline::REVIEW,
        "a picture of the listing is not the file that was reviewed, or the listing's images changed, and no image is sent that the content review has to look at again."
      )
    end

    def step_due(name, about)
      blocker("preparation_due", "The preparation is due (step \"#{name}\"): #{about} Prepare the product again (\"Prepare again\"), then read the shop again.")
    end

    # A write the app has no scope for would be refused halfway.
    def check_scopes(plan)
      granted = @client.query(Mutations::GRANTED_SCOPES).data.dig("currentAppInstallation", "accessScopes").map { |scope| scope["handle"] }
      needed = @maintain ? Scopes::STOCK : Scopes::WRITING + (plan.creates.any? ? Scopes::OPTIONAL : [])
      missing = Scopes.missing(needed, granted)
      return if missing.empty?

      # What counts is what the shop granted, not what the app's version asks for.
      detail = "The shop has not granted the app #{missing.join(', ')}: release a version of the app with these scopes and approve them in the shop."
      @write ? blocker("scopes_missing", detail) : note("scopes_missing", "#{detail} A write would be refused.")
    end

    # --- steps ----------------------------------------------------------------

    # about: what a step is about, for a person (a maintenance run's SKU and numbers).
    def step(name, status, operation: nil, variables: nil, result: nil, errors: [], about: nil)
      @steps << { "name" => name, "status" => status, "operation" => operation, "variables" => variables, "result" => result, "errors" => errors.presence, "about" => about }.compact
    end

    # Sends one mutation, or records what would be sent. Returns the
    # mutation's payload when the shop accepted it.
    def mutate(name, document, variables, payload, about: nil)
      operation = Document.name(document)
      return step(name, "planned", operation: operation, variables: variables, about: about) && nil unless @write

      @refused_unheard = false
      @sent = true
      data = @client.query(document, variables).data[payload].to_h
      errors = Array(data["userErrors"]).map { |error| error.slice("field", "message", "code").compact }
      step(name, errors.empty? ? "ok" : "refused", operation: operation, variables: variables, errors: errors, about: about)
      data if errors.empty?
    rescue Shopify::Error => e
      # What the shop turns down before it runs a request (a token, an access, THROTTLED): nothing was written.
      @refused_unheard = [ AuthenticationError, AccessDeniedError, ThrottledError ].any? { |kind| e.is_a?(kind) } && !e.is_a?(RateLimitedError)
      step(name, "failed", operation: operation, variables: variables, errors: [ { "message" => e.message } ], about: about)
      nil
    end

    # A studio the shop does not have. The plan is built again afterwards,
    # so that the product points at the new entry.
    def create_entries(plan)
      plan.creates.each do |entry|
        definition = @client.query(Mutations::ENTRY_TYPE, { "type" => entry["type"] }).data["metaobjectDefinitionByType"].to_h
        required = Array(definition["fieldDefinitions"]).select { |field| field["required"] }.map { |field| field["key"] } - [ definition["displayNameKey"] ]
        if definition["displayNameKey"].blank? || required.any?
          step("create_entry", "failed", errors: [ { "message" => "A #{entry['type']} entry needs more than a name (#{required.join(', ').presence || 'no name field'}): create \"#{entry['name']}\" in the shop." } ])
          next
        end

        if @write && (reason = @may_create_entry&.call(entry, sent: @sent))
          blocker("studio_in_shop", reason)
          next
        end

        created = mutate("create_entry", Mutations::CREATE_ENTRY, { "metaobject" => Mutations.entry_input(entry["type"], entry["name"], definition) }, "metaobjectCreate")
        next unless created

        node = created["metaobject"]
        References.add_entry(type: entry["type"], shop_id: node["id"], handle: node["handle"], name: node["displayName"].presence || entry["name"], now: @now.call)
      end
      @write && !failed? && !blocked? ? build_plan : plan
    end

    # The draft, and at once the row that says the shop has it: from here on
    # the product is completed and never created again.
    def create_product(plan)
      raise Error, "The plan still points at an entry that does not exist." if @write && plan.metafields.any? { |field| field["pending"] }

      # The input names the category by its ID; a person reads its full name.
      about = { "category" => plan.product.dig("category", "fullName") }.compact.presence
      created = mutate("create_product", Mutations::CREATE_PRODUCT, { "input" => Mutations.product_input(plan) }, "productSet", about: about)
      return plan unless created

      # What the creating call gave each variant: a plan of a linked product names no starting stock.
      @sent_stock = plan.variants.to_h { |row| [ row["key"], row["quantity"] ] }

      id = created.dig("product", "id")
      unless id.to_s.match?(ShopProduct::ID)
        @steps.last.merge!("status" => "failed", "errors" => [ { "message" => "The shop accepted the product and named no ID: look for it in the shop before anything is pushed again." } ])
        return plan
      end

      link = @prepared.create_shop_product!(shopify_product_id: id, origin: "created", title: created.dig("product", "title"), linked_by: @by)
      EventLog.info("shopify.product_created", prepared_product: @prepared.id, shop_product: id)
      # Which variant is which, and the starting stock: the import manages it from here on.
      mapped = Stock::Mapping.created!(@prepared, link, plan, created.dig("product", "variants", "nodes"), run_id: @run_id, by: @by, now: @now.call)
      @creation_mapped = mapped.size == plan.variants.size
      build_plan
    end

    # A push that something stops before it read the shop's product. It asks
    # whether the shop still has the linked one all the same (#171): a product
    # that is paused, or that a person made again by hand (sku_in_shop), would
    # otherwise show the status it had before it was deleted. The push is
    # blocked already, and nothing is sent.
    def stopped(plan)
      missed = !@maintain && linked_product_gone?(plan)
      blocker(ShopPush::MISSING, "The shop no longer has #{@prepared.shop_product.shopify_product_id}. It is not created again: a person decides what becomes of the product.") if missed
      finish("blocked", plan)
    end

    # Only a complete answer without the product says so. A request that
    # failed says nothing, and where the shop's products could not be read a
    # moment ago it is not asked again. That the shop has the product is not
    # recorded either: this run did not read it (PushAndActivate.lifted?).
    def linked_product_gone?(plan)
      link = @prepared.shop_product
      return false if link.nil? || plan.blockers.any? { |problem| problem.code == "shop_not_read" }

      !ProductState.exists?(link.shopify_product_id, client: @client)
    rescue Shopify::Error => e
      EventLog.warn("shopify.linked_product_not_read", prepared_product: @prepared.id, error: e.class.name)
      false
    end

    # The shop's product as it is; for a dry run of a new product, as the
    # creating call would leave it.
    def state_of(plan)
      return read_state(plan) if plan.target

      product = plan.product
      names = plan.variants.first.to_h["options"].to_h.keys
      ProductState::State.new(
        id: NEW_PRODUCT, title: product["title"], handle: nil, status: ProductPlan::STATUS, vendor: product["vendor"], product_type: product["productType"],
        category: product["category"], tags: product["tags"], template: product["templateSuffix"], description_html: product["descriptionHtml"], media_count: 0, media: [],
        options: (names.presence || [ ProductState::DEFAULT_OPTION ]).map { |name| { "id" => "(the option #{name})", "name" => name } },
        variants: plan.variants.map do |row|
          row.slice("sku", "price", "cost", "tracked", "inventoryPolicy").merge(
            "id" => "(the variant #{row['sku']})", "options" => row["options"].presence || { ProductState::DEFAULT_OPTION => ProductState::DEFAULT_VALUE }
          )
        end,
        metafields: plan.metafields.to_h { |field| [ field["key"], { "type" => field["type"], "value" => Mutations.metafield_value(field) } ] },
        publications: [], published: [], selling_plan_groups: [], translations: references.translation_locales.to_h { |locale| [ locale, { "options" => {} } ] }
      )
    end

    # The shop's product as it is now, and the status it was last seen with.
    def read_state(plan, stock: false)
      location = plan.stock_location&.dig("id") if stock
      state = ProductState.read(plan.target["id"], locales: references.translation_locales, client: @client, stock_at: location)
      @shop_status = state&.status
      place_read(state)
      state
    end

    # What every run that read the shop's product keeps of it: its warehouse
    # location, so that the scheduled run need not read the product again to
    # know what it is (#168; ShopProduct#record_place!).
    def place_read(state)
      link = @prepared.shop_product
      return unless state && link&.shopify_product_id == state.id

      link.record_place!(state.metafields.dig(WarehousePlace::KEY, "value").presence, released: place_entries&.to&.shop_id, now: @now.call)
    end

    def place_entries = WarehousePlace.entries(references)

    # --- what the product lacks -------------------------------------------------

    def apply(completion)
      id = completion.shop_product_id
      parts = completion.additions.group_by { |addition| addition.field.split(".").first }
      update_product(id, parts["product"].to_a, parts["media"].to_a)
      update_variants(id, parts["variant"].to_a)
      # Before the other translations: those are registered against the English text as it then is.
      write_released_lines(id)
      set_metafields(parts["metafield"].to_a)
      register_translations(parts["translation"].to_a)
      publish(id, parts["publication"].to_a)
      assign_selling_plan(id, parts["selling_plan"].to_a)
    end

    def update_product(id, fields, media)
      return if fields.empty? && media.empty?

      variables = { "product" => { "id" => id }.merge(fields.to_h { |addition| [ addition.field.delete_prefix("product."), addition.value ] }) }
      variables["media"] = Mutations.media_input(media.first.value) if media.any?
      mutate(media.any? ? "images" : "product_fields", Mutations::UPDATE_PRODUCT, variables, "productUpdate")
    end

    def update_variants(id, additions)
      return if additions.empty?

      variants = additions.group_by(&:target).map do |variant, own|
        { "id" => variant, "inventoryItem" => own.to_h { |addition| [ addition.field.delete_prefix("variant."), addition.value ] } }
      end
      mutate("variants", Mutations::UPDATE_VARIANTS, { "productId" => id, "variants" => variants }, "productVariantsBulkUpdate")
    end

    def set_metafields(additions)
      return if additions.empty?

      fields = additions.map { |addition| addition.value.slice("namespace", "key", "type").merge("ownerId" => addition.target, "value" => Mutations.metafield_value(addition.value)) }
      mutate("metafields", Mutations::SET_METAFIELDS, { "metafields" => fields }, "metafieldsSet")
    end

    # A translation is registered against the text it translates: the
    # digest of that text is read first.
    def register_translations(additions)
      additions.group_by(&:target).each do |resource, own|
        digests = @write ? digests_of(resource) : Hash.new("(read before the write)")
        translations = own.map do |addition|
          _, locale, kind = addition.field.split(".")
          key = kind == "option" ? "name" : kind
          { "locale" => locale, "key" => key, "value" => addition.value, "translatableContentDigest" => digests[key] }
        end
        without = translations.select { |translation| translation["translatableContentDigest"].nil? }
        if without.any?
          step("translations", "failed", errors: [ { "message" => "#{resource} has no text for #{without.map { |translation| translation['key'] }.uniq.join(', ')} to translate." } ])
          next
        end
        mutate("translations", Mutations::REGISTER_TRANSLATIONS, { "resourceId" => resource, "translations" => translations }, "translationsRegister")
      end
    end

    def digests_of(resource)
      content = @client.query(Mutations::TRANSLATABLE, { "id" => resource }).data.dig("translatableResource", "translatableContent")
      Array(content).to_h { |entry| [ entry["key"], entry["digest"] ] }
    end

    # --- the lines of the letters a person released ---------------------------------

    # What the released lines add to the texts the shop has, read before
    # anything is sent. Nothing is asked for a product nobody released
    # lines of. A write rests on a dry run a person confirmed, or leaves
    # them out; and it sends the texts that dry run listed or nothing at all.
    def read_released_lines(plan)
      return if plan.target.nil?

      lines = ReleasedLines.call(@prepared, client: @client, references: references)
      if @write && confirmed_by_person? && (lines.nil? || lines.lapsed?) && ReleasedLines.texts_of(@confirms).any?
        blocker("lines_no_longer_released", "The dry run listed the lines of the letters, and their release does not hold any more: nothing was sent.")
      end
      return if lines.nil?

      if @write && !confirmed_by_person?
        lines = lines.without_texts(ProductPlan::Problem.new(code: "version_lines_not_confirmed", blocks: false, detail: UNCONFIRMED_LINES)) if lines.pending?
      elsif @write && !lines.lapsed? && lines.texts != ReleasedLines.texts_of(@confirms)
        blocker("description_changed_in_shop", "The shop's description, or one of its translations, is not what the dry run read: the text it listed is not written, and nothing was sent.")
      end
      @problems.concat(lines.problems)
      @lines = lines
    end

    def confirmed_by_person? = @confirms.present? && !Imports::Automation.scheduled_name?(@by)

    # The English text first, then every other language against its digest,
    # in one request: Shopify marks the translations of a text that changed
    # as outdated, and a new one is registered against the text it is of.
    def write_released_lines(id)
      return unless @lines&.pending?
      return if @lines.english && !write_english(id)
      return if @lines.translations.empty?

      digest = @write ? digest_of_released(id) : "(read before the write)"
      return if digest.nil? || !translations_unchanged?

      translations = @lines.translations.map { |locale, text| { "locale" => locale, "key" => ReleasedLines::KEY, "value" => text, "translatableContentDigest" => digest } }
      send_released(@lines.translations.keys) do
        mutate(ReleasedLines::TRANSLATIONS_STEP, Mutations::REGISTER_TRANSLATIONS, { "resourceId" => id, "translations" => translations }, "translationsRegister",
               about: { "added" => @lines.added.except(ReleasedLines::PRIMARY) })
      end
    end

    # Sends the block for these languages, once per release: that it was sent
    # is written down before, so that it counts also where no answer comes,
    # and taken back only where the shop refused it.
    def send_released(languages)
      return yield unless @write

      release = Imports::VersionLineRelease.new(@prepared)
      new = release.sent!(languages)
      yield
      release.refused!(new) if @steps.last["status"] == "refused"
    end

    # The last look before the translations are registered: the texts they
    # begin with are still the shop's.
    def translations_unchanged?
      return true unless @write

      before = @lines.before.except(ReleasedLines::PRIMARY)
      return true if released_now(before.keys).transform_values { |text| text&.value } == before

      step(ReleasedLines::TRANSLATIONS_STEP, "failed", errors: [ { "message" => "A translation of the shop's description changed just now: the lines of the letters were not added to the other languages." } ])
      false
    end

    # Whether the translations follow. The texts are read once more right
    # before the write: Shopify has no compare-and-set for a description.
    # They follow an update without an answer too: whether the shop took it
    # is read there, and a language must not be left behind it.
    def write_english(id)
      if @write && released_now(@lines.before.keys).transform_values { |text| text&.value } != @lines.before
        step(ReleasedLines::STEP, "failed", errors: [ { "message" => "The shop's description changed just now: the lines of the letters were not added." } ])
        return false
      end

      send_released([ ReleasedLines::PRIMARY ]) do
        mutate(ReleasedLines::STEP, Mutations::UPDATE_PRODUCT, { "product" => { "id" => id, "descriptionHtml" => @lines.english } }, "productUpdate", about: @lines.about)
      end
      @steps.last["status"] != "refused"
    end

    # The digest of the English text the shop has now, where that is the one
    # the translations are of; nil, with a step that says so, where it is not.
    def digest_of_released(id)
      content = Array(@client.query(ReleasedLines::CONTENT, { "id" => id }).data.dig("translatableResource", "translatableContent")).detect { |entry| entry["key"] == ReleasedLines::KEY }.to_h
      wanted = @lines.english || @lines.now
      return content["digest"] if content["digest"].present? && ReleasedLines.visible(content["value"]) == ReleasedLines.visible(wanted)

      step(ReleasedLines::TRANSLATIONS_STEP, "failed", errors: [ { "message" => "The shop's English description is not the one the lines were added to: its other languages were left as they are." } ])
      nil
    end

    # What the shop shows of the lines after the write: every text as it was
    # sent, the shop's own words in front as they were, and no language outdated.
    def lines_after_write
      # What the shop has now is written down beside the release, for the page
      # and the filter; without a release nobody reads it, and what was read before is over.
      Imports::VersionLineRelease.new(@prepared).forget_reading! if @lines.nil? && sent_description?
      ReleasedLines.call(@prepared, client: @client, references: references) if @lines && (@lines.pending? || sent_description?)
      return [] unless @lines&.pending?

      now = released_now(@lines.texts.keys)
      missing = @lines.texts.keys.select { |language| now[language].nil? || now[language].outdated || ReleasedLines.visible(now[language].value) != ReleasedLines.visible(@lines.texts[language]) }
      missing.each { |language| note("still_missing", "#{ReleasedLines::FIELD}: the #{language} description does not show the lines as they were sent, or is outdated.") }
      changed = (@lines.texts.keys - missing).reject { |language| now[language].value.start_with?(@lines.before[language]) }
      changed.each { |language| note("description_rewritten", "The shop wrote the HTML of the #{language} description anew when it saved it: its words are the same.") }
      missing
    end

    def sent_description? = @steps.any? { |entry| entry["name"].in?(%w[product_fields images]) && entry.dig("variables", "product").to_h.key?("descriptionHtml") }

    def released_now(languages) = ReleasedLines.now_in_shop(@prepared, languages, client: @client, references: references)

    def publish(id, additions)
      return if additions.empty?

      mutate("sales_channels", Mutations::PUBLISH, { "id" => id, "input" => additions.map { |addition| { "publicationId" => addition.value } } }, "publishablePublish")
    end

    # The instalment plan belongs to Seal: the product is appended to Seal's
    # rule, once. Seal is asked first whether the rule has it already, so
    # that no call is repeated.
    def assign_selling_plan(id, additions)
      addition = additions.first or return
      name = addition.value["name"]
      return step("selling_plan", "skipped", errors: [ { "message" => "No way into \"#{name}\" is built for a group this app owns." } ]) unless addition.value["via"] == "seal"
      return step("selling_plan", "skipped", errors: [ { "message" => "Seal is not configured (SEAL_API_TOKEN): \"#{name}\" has to be assigned by hand." } ]) unless @seal.configured?

      rule = Seal::Rules.new(client: @seal).named(name)
      return step("selling_plan", "skipped", errors: [ { "message" => "Seal has no rule, or more than one, with the name \"#{name}\": it has to be assigned by hand." } ]) if rule.nil?

      variables = { "rule" => rule.id, "product" => id }
      return step("selling_plan", "ok", operation: "seal: nothing to do", variables: variables, result: "Seal's rule lists the product already.") if rule.includes?(id)
      return step("selling_plan", "planned", operation: "seal: append-product-variants", variables: variables) unless @write

      @seal.append_products(rule_id: rule.id, product_ids: [ id[/\d+\z/] ])
      step("selling_plan", "ok", operation: "seal: append-product-variants", variables: variables)
    rescue Seal::Error => e
      step("selling_plan", "failed", operation: "seal", errors: [ { "message" => e.message } ])
    end

    # --- reading back -------------------------------------------------------------

    # Reads the product again. A request that was accepted is no proof that
    # the value is there: an image the shop took is processed afterwards and
    # may fail, and the starting stock is where the creating call put it or
    # it is not.
    def verified
      plan = build_plan
      state = read_back(plan)
      left = Completion.call(plan, state, references: references, own_skus: own_skus(plan))
      left.additions.each { |addition| note("still_missing", "#{addition.field}: #{addition.shows.squish.truncate(80)} is still missing after the write.") }
      differences = @action == "create" ? differences_of(left) + stock_differences(plan, state, left) : []
      map_created(plan, state, left) if @action == "create" && !@creation_mapped
      differences.each { |difference| note("differs_after_write", difference) }
      # What became of the images counts for the run that sent them.
      images = sent_images? ? left.image_trouble : []
      @problems.concat(images)
      lines = lines_after_write
      return "failed" if failed?

      left.additions.empty? && lines.empty? && differences.empty? && images.empty? ? "done" : "incomplete"
    end

    # The creating call's answer named not every variant: they are paired
    # from the reading, with what this run sent as their starting stock.
    def map_created(plan, state, left)
      return unless state && @prepared.reload.shop_product&.created?

      sent = @steps.detect { |entry| entry["name"] == "create_product" && entry["status"] == "ok" } or return
      creation = Stock::Mapping::Creation.new(variants: Stock::Mapping.sent_variants(sent.dig("variables", "input", "variants")), renamed: [],
                                              run_id: @run_id, by: @by, at: @now.call, push_id: nil)
      Stock::Mapping.from_reading!(@prepared, plan, state, left.variants, creation: creation)
      missing = plan.variants.size - @prepared.shop_product.shop_variants.count
      note("stock_not_recorded", "#{missing} of the new product's variants could not be told apart in the shop: their stock is not managed until they are.") if missing.positive?
    end

    def differences_of(left)
      left.kept.map { |kept| "#{kept.field}: the shop has \"#{kept.shop.truncate(80)}\", the plan says \"#{kept.plan.truncate(80)}\"." }
    end

    def sent_images? = @steps.any? { |entry| entry["name"] == "images" && entry["status"] == "ok" }

    # The product after the write. Images that were just sent are given a
    # moment: the shop takes them at once and processes them afterwards.
    def read_back(plan)
      state = read_state(plan, stock: @action == "create")
      return state unless state && sent_images?

      IMAGE_WAITS.each do |seconds|
        break if state.media_waiting.empty?

        @sleeper.call(seconds)
        images = ProductState.media(state.id, client: @client)
        state = state.with(media: images, media_count: images.size)
      end
      state
    end

    # The starting stock of a product that was just created, at the location
    # it was sent to. It is compared this once: later it is the shop's.
    def stock_differences(plan, state, left)
      place = plan.stock_location or return []

      plan.variants.filter_map do |row|
        variant = state.variants.detect { |found| found["id"] == left.variants[row["key"]] } or next
        sent = @sent_stock.to_h[row["key"]]
        next if variant["available"] == sent

        "variant.stock (#{row['sku']}): the shop has #{variant['available'].nil? ? 'no stock' : variant['available']} at #{place['name']}, the plan says #{sent}."
      end
    end

    # --- activating a draft -------------------------------------------------------

    # A draft becomes visible to customers by a run that was told to
    # activate and does nothing else. It reads the shop's product and sends
    # the status only when
    #
    # * the import created the product (a product the shop had before keeps
    #   the status a person gave it),
    # * the shop has it as a draft (an archived one was archived by a person),
    # * nothing the plan names is missing, nothing differs from the plan, and
    #   every image is there and processed.
    #
    # Whatever is missing is for a push first, and whatever differs for a
    # person: the import activates what it planned and nothing else.
    def activation(plan)
      target = plan.target
      return refuse(plan, "nothing_to_activate", "The shop has no product for this one yet: push it first. It is created as a draft.") if target.nil?
      unless target["origin"] == "created"
        return refuse(plan, "not_created_by_import", "The shop had #{target['id']} before the import met it: its status is a person's and is not changed.")
      end

      state = read_state(plan)
      completion = Completion.call(plan, state, references: references)
      @problems.concat(completion.problems)
      return finish("blocked", plan) if completion.blocked?

      if state.active?
        note("already_active", "The shop's product is active already: there is nothing to activate.")
        return finish(@write ? "done" : "planned", plan)
      end
      return refuse(plan, "not_a_draft", "The shop's product is #{state.status.to_s.downcase}, not a draft: a person made it so, and it stays.") unless state.draft?

      lines = ReleasedLines.call(@prepared, client: @client, references: references)
      unverified(completion, lines)
      return finish("blocked", plan) if blocked?

      mutate(ACTIVATE, Mutations::UPDATE_PRODUCT, { "product" => { "id" => state.id, "status" => ProductState::ACTIVE } }, "productUpdate")
      finish(@write ? activated(plan) : "planned", plan)
    end

    def refuse(plan, code, detail)
      blocker(code, detail)
      @shop_status ? finish("blocked", plan) : stopped(plan)
    end

    # What keeps the draft from being what the plan says. lines: what became
    # of the lines a person released, nil where nobody did. Lines the draft
    # lacks and no push can add are in the way too, with the notes that say
    # why; lines that were there and that a person took out are not.
    def unverified(completion, lines)
      if lines&.lacking? && !lines.pending?
        @problems.concat(lines.problems)
        blocker("draft_incomplete", "The draft still lacks #{ReleasedLines::FIELD}, and no push can add them now: a note says why.")
      end
      lacking = (lines&.pending? ? [ ReleasedLines::FIELD ] : []) + completion.additions.map(&:field) + completion.notes("variant_not_in_shop", "assumption_not_added").map(&:code)
      if lacking.any?
        blocker("draft_incomplete", "The draft still lacks #{lacking.uniq.join(', ')}: push it first. A draft is activated once nothing is missing.")
      end
      if completion.kept.any?
        # 80, as after a write: two of Shopify's categories under
        # "Collectibles" share their first 49 characters.
        differences = completion.kept.map { |kept| "#{kept.field} (the shop: #{kept.shop.truncate(80)}; the plan: #{kept.plan.truncate(80)})" }
        blocker("draft_differs", "The draft is not what the plan says in #{differences.join(', ')}. A person settles that, in the shop or in the prepared product, or activates the draft in the shop.")
      end
      return if completion.image_trouble.empty?

      blocker("images_not_ready", "Not every image of the draft is processed: #{completion.image_trouble.map(&:code).join(', ')}. A draft is activated once all of them are.")
    end

    # The status is read back like everything else.
    def activated(plan)
      return "failed" if failed?

      state = read_state(plan)
      unless state&.active?
        note("still_missing", "status: the shop's product is #{state ? state.status.to_s.downcase : 'gone'} after the write, not active.")
        return "incomplete"
      end

      EventLog.info("shopify.product_activated", prepared_product: @prepared.id, shop_product: state.id)
      # A channel may take a while, or want something of its own first.
      pending = plan.publications.reject { |channel| state.published.include?(channel["id"]) }
      if pending.any?
        note("channels_pending", "The product is active. #{pending.size} of its #{plan.publications.size} sales channels do not show it as published yet: #{pending.map { |channel| channel['name'] }.join(', ')}.")
      end
      "done"
    end

    # --- the end ------------------------------------------------------------------

    def finish(status, plan)
      # A dry run cannot fail to write: what would stop a write stops it.
      status = "blocked" if !@write && status == "failed"
      problems = (plan&.problems.to_a + @problems).uniq
      # What the shop was found to have and the digest of the plan the push
      # started from: what a person decides about, and confirms, later.
      push = @finished = @prepared.shop_pushes.create!(
        action: @action, dry_run: !@write, status: status, started_by: @by, shopify_product_id: @prepared.reload.shop_product&.shopify_product_id, run_id: @run_id,
        product_status: @shop_status, steps: @steps, problems: problems.map(&:to_h), matches: @matches, plan_digest: @digest, finished_at: @now.call
      )
      EventLog.info("shopify.push", prepared_product: @prepared.id, action: @action, status: status, dry_run: !@write, steps: @steps.size)
      push
    end
  end
end
