namespace :shopify do
  desc "Read how the shop is set up (read-only; writes a report under tmp/shopify). " \
       "Options: PRODUCTS=5 SAMPLE_QUERY=tag:SMM SCAN=2000 SELLING_PLAN_GROUP=gid://shopify/SellingPlanGroup/… FIND=<id>,<id>"
  task inspect: :environment do
    unless FeedSettings.shopify_configured?
      missing = []
      missing << "SHOPIFY_SHOP_DOMAIN (the shop's <name>.myshopify.com domain)" unless FeedSettings.shopify_shop_domain
      unless FeedSettings.shopify_admin_token || (FeedSettings.shopify_client_id && FeedSettings.shopify_client_secret)
        missing << "SHOPIFY_CLIENT_ID and SHOPIFY_CLIENT_SECRET (or SHOPIFY_ADMIN_TOKEN of an older custom app)"
      end
      abort "Shopify is not configured. Nothing was sent. Missing: #{missing.join('; ')}. See docs/SHOPIFY.md."
    end

    number = ->(key, default) { ENV[key].to_s.match?(/\A\d+\z/) ? ENV[key].to_i : default }
    inspection = Shopify::Inspection.new(
      sample: number.call("PRODUCTS", 5), scan_limit: number.call("SCAN", 2_000),
      sample_query: ENV.key?("SAMPLE_QUERY") ? ENV["SAMPLE_QUERY"] : Shopify::Inspection::SAMPLE_QUERY,
      selling_plan_group: ENV["SELLING_PLAN_GROUP"]
    )

    begin
      report = inspection.call
    rescue Shopify::Error => e
      abort "The inspection ended: #{e.message}"
    end

    path = Shopify::InspectionReport.write(report)
    puts Shopify::InspectionReport.summary(report, references: ENV["FIND"].to_s.split(","))
    puts "Full report: #{path}"
  end

  desc "Read what a product in the shop refers to (location, sales channels, languages, metafield definitions and their entries, " \
       "Shopify's standard category of a new product) and take the shop's franchises into the directory. Sends queries only."
  task references: :environment do
    abort "Shopify is not configured. Nothing was sent. See docs/SHOPIFY.md." unless Shopify::Client.new.configured?

    begin
      result = Shopify::ReferenceSync.call
    rescue Shopify::Error => e
      abort "The shop's references were not read, and what was stored is unchanged: #{e.message}"
    end

    puts "Shop references read at #{result.reading.read_at.utc.iso8601} (nothing was changed in the shop):"
    result.reading.counts.sort.each { |kind, count| puts "  #{kind.ljust(34)} #{count}" }
    references = Shopify::References.latest
    category = references.standard_category
    puts "", category ? "Shopify's standard category of a new product: #{category.name} (#{category.shop_id})." : Shopify::ProductPlan.category_missing(references.standard_category_search)
    if (franchises = result.franchises)
      puts "", "Franchises of the shop in the directory: #{franchises.linked} linked, of these #{franchises.created} new."
      puts "  The shop has these names more than once (the first entry is used): #{franchises.duplicates.uniq.join(', ')}" if franchises.duplicates.any?
      puts "  Prepared products looked at again: #{result.products_refreshed}"
    else
      puts "", "The shop defines no franchise metafield (#{Shopify::References::NAMESPACE}.franchise): no franchise was taken over."
    end
  end

  desc "What prepared products would be in the shop (a plan; nothing is written). Options: PRODUCTS=12,15 (supplier product IDs; " \
       "default: every product that is ready) LIMIT=20 CHECK=no (do not ask the shop for existing SKUs and titles)"
  task plan: :environment do
    ids = ENV["PRODUCTS"].to_s.split(",").filter_map { |id| id.strip[/\A\d+\z/]&.to_i }
    limit = ENV["LIMIT"].to_s.match?(/\A\d+\z/) ? ENV["LIMIT"].to_i : 20
    scope = PreparedProduct.includes(:franchise, :variants, :supplier_product, :shop_product, images: :product_image).order(:id)
    scope = ids.any? ? scope.joins(:sources).where(prepared_product_sources: { product_id: ids }).distinct : scope.in_state("ready")
    products = scope.limit(limit).to_a
    abort "No prepared product was found#{ids.any? ? ' for these IDs' : ' that is ready'}. See bin/rails imports:status." if products.empty?

    references = Shopify::References.latest
    client = Shopify::Client.new
    existing = Shopify::ExistingProducts.new(client: client) if client.configured? && ENV["CHECK"].to_s.strip.downcase != "no"

    completions = {}
    begin
      plans = products.map { |prepared| Shopify::ProductPlan.call(prepared, references: references, existing: existing) }
      plans.select(&:target).each do |plan|
        next unless existing

        state = Shopify::ProductState.read(plan.target["id"], locales: references.translation_locales, client: client)
        completions[plan.prepared_id] = Shopify::Completion.call(plan, state, references: references)
      end
    rescue Shopify::Error => e
      abort "The shop could not be asked: #{e.message}"
    end

    products.zip(plans).each { |prepared, plan| puts Shopify::PlanReport.text(plan, prepared, completion: completions[plan.prepared_id]), "" }
    open = plans.reject { |plan| plan.blocked? || completions[plan.prepared_id]&.blocked? }
    fresh, known = open.partition { |plan| plan.target.nil? }
    puts "#{fresh.size} of #{plans.size} could be created as drafts. In the shop already: #{known.size}, " \
         "of these lacking something: #{known.count { |plan| completions[plan.prepared_id]&.additions&.any? }}. " \
         "Nothing was written: a plan only reads (bin/rails shopify:push brings a product into the shop)."
    puts "The shop was #{existing ? 'asked' : 'not asked'} for existing products."
    if plans.any? { |plan| plan.target.nil? && plan.blockers.any? { |problem| %w[sku_in_shop title_in_shop similar_in_shop].include?(problem.code) } }
      puts "A product the shop already has is completed once it is linked: bin/rails shopify:link."
      puts "Where it is another statue, say so there: ANOTHER_STATUE=yes."
    end
    puts "Full plans: #{Shopify::PlanReport.write(plans, completions: completions)}"
  end

  desc "Find the shop's product for prepared products that have none yet (asks the shop; a link is a row of this application, " \
       "the shop is not changed). Options: CONFIRM=yes BY=<your name> (link what is certain: the one product with the whole title) " \
       "PRODUCT=<supplier product ID> SHOP_PRODUCT=<the shop's product ID> BY=<your name> (link one by your word) " \
       "PRODUCT=<supplier product ID> UNLINK=yes BY=<your name> " \
       "PRODUCT=<supplier product ID> SHOP_PRODUCT=<the shop's product ID> ANOTHER_STATUE=yes|undo BY=<your name> " \
       "(the shop's product is another statue: that the shop has it no longer stands in the way)"
  task link: :environment do
    client = Shopify::Client.new
    abort "Shopify is not configured. Nothing was sent. See docs/SHOPIFY.md." unless client.configured?

    by = ENV["BY"].to_s.strip.presence
    ids = ENV["PRODUCT"].to_s.split(",").filter_map { |id| id.strip[/\A\d+\z/]&.to_i }
    scope = PreparedProduct.includes(:franchise, :variants, :supplier_product, :shop_product, images: :product_image).order(:id)
    scope = ids.any? ? scope.joins(:sources).where(prepared_product_sources: { product_id: ids }).distinct : scope.where(state: %w[ready review])
    links = Shopify::ProductLinks.new(existing: Shopify::ExistingProducts.new(client: client))
    by_hand = ENV["SHOP_PRODUCT"].to_s.strip.presence
    unlink = ENV["UNLINK"].to_s.strip.downcase == "yes"
    another = ENV["ANOTHER_STATUE"].to_s.strip.downcase.presence
    abort "ANOTHER_STATUE is yes or undo. Nothing was decided." if another && %w[yes undo].exclude?(another)
    abort "Name the shop's product: SHOP_PRODUCT=<the shop's product ID>. Nothing was decided." if another && by_hand.nil?

    begin
      if by_hand || unlink
        abort "#{another ? 'Another statue' : 'A link'} is a decision and needs a name: BY=<your name>." unless by
        products = scope.to_a
        abort "Name exactly one product: PRODUCT=<supplier product ID>." unless ids.one? && products.one?

        prepared = products.first
        if unlink
          changed = Imports::Decisions.new(prepared, by: by).unlink_shop_product
          puts changed ? "Prepared product #{prepared.id} is no longer linked to a product of the shop." : "Prepared product #{prepared.id} had no link."
        elsif another == "yes"
          changed = links.declare_other_statue(prepared, by_hand, by: by)
          other = prepared.reload.other_statues.find_by!(shopify_product_id: ShopProduct.gid(by_hand))
          puts "Prepared product #{prepared.id}: #{other.shopify_product_id} \"#{other.title}\" #{changed ? 'is now' : 'was already'} said to be another statue. " \
               "That the shop has it no longer stands in the way."
          if other.skus.any?
            puts "It has the SKU #{other.skus.join(', ')}: the product gets a numbered one when it is prepared again " \
                 "(bin/rails imports:prepare PRODUCTS=#{ids.sole})."
          elsif other.basis == "title"
            puts "It has this product's title: the product gets a number when it is prepared again " \
                 "(bin/rails imports:prepare PRODUCTS=#{ids.sole})."
          end
        elsif another == "undo"
          changed = Imports::Decisions.new(prepared, by: by).withdraw_other_statue(by_hand)
          puts changed ? "Prepared product #{prepared.id}: #{ShopProduct.gid(by_hand)} is no longer said to be another statue." : "Prepared product #{prepared.id}: nothing was said about #{ShopProduct.gid(by_hand)}."
        else
          changed = links.link(prepared, by_hand, by: by)
          link = prepared.reload.shop_product
          puts "Prepared product #{prepared.id} #{changed ? 'is now' : 'was already'} linked to #{link.shopify_product_id} \"#{link.title}\"."
        end
        next
      end

      confirm = ENV["CONFIRM"].to_s.strip.downcase == "yes"
      abort "A link is a decision and needs a name: BY=<your name>." if confirm && by.nil?
      products = scope.where.missing(:shop_product).to_a
      abort "No prepared product without a link was found#{' for these IDs' if ids.any?}." if products.empty?

      linked = 0
      certain = 0
      products.each do |prepared|
        proposal = links.proposal(prepared)
        puts "Prepared product #{prepared.id}#{" (supplier product #{prepared.supplier_product.id})" if prepared.supplier_product}: #{prepared.title || '(no title)'}"
        puts "  The shop has nothing like it." if proposal.matches.empty?
        proposal.matches.each do |match|
          mark = if proposal.others.include?(match.product_id) then "said to be another statue"
          elsif proposal.taken.include?(match.product_id) then "linked to another prepared product"
          elsif match == proposal.certain then "certain"
          else "for a person to decide"
          end
          puts "  #{match.basis.ljust(8)} #{match.product_id} (#{match.status.to_s.downcase}) \"#{match.title}\": #{mark}"
          puts "           #{Shopify::Likeness.sentence(match.agreed)}" if match.agreed
        end
        next unless proposal.certain

        certain += 1
        linked += 1 if confirm && links.link_certain(proposal, by: by)
      end
      puts "", "#{certain} of #{products.size} have exactly one product in the shop with the whole title."
      puts confirm ? "#{linked} were linked. The shop was not changed." : "Nothing was linked. Link them with CONFIRM=yes BY=<your name>."
      puts "Link another one by your word: PRODUCT=<supplier product ID> SHOP_PRODUCT=<the shop's product ID> BY=<your name>."
      puts "Say that a product of the shop is another statue: PRODUCT=<supplier product ID> SHOP_PRODUCT=<the shop's product ID> ANOTHER_STATUE=yes BY=<your name>."
    rescue Shopify::Error => e
      abort "The shop could not be asked: #{e.message}"
    rescue Imports::Error => e
      abort "#{another ? 'Nothing was decided' : 'Not linked'}: #{e.message}"
    end
  end

  desc "Which of the import's products the shop may have twice: created, linked and ready ones another product of the shop is like, and what agreed. " \
       "Sends queries only and writes nothing. Options: PRODUCTS=12,15 (supplier product IDs; default: every product that is linked or ready)"
  task duplicates: :environment do
    client = Shopify::Client.new
    abort "Shopify is not configured. Nothing was sent. See docs/SHOPIFY.md." unless client.configured?

    ids = ENV["PRODUCTS"].to_s.split(",").filter_map { |id| id.strip[/\A\d+\z/]&.to_i }
    scope = ids.any? ? PreparedProduct.where(id: PreparedProductSource.where(product_id: ids).select(:prepared_product_id)) : Shopify::DuplicateReport.scope
    abort "No prepared product #{ids.any? ? 'was found for these IDs' : 'is linked or ready'}. Nothing was sent." if scope.none?

    begin
      puts Shopify::DuplicateReport.text(Shopify::DuplicateReport.new(client: client).call(scope))
    rescue Shopify::Error => e
      abort "The shop could not be asked: #{e.message}"
    end
  end

  desc "Bring prepared products into the shop: create a draft, or add what a linked product lacks. A DRY RUN unless WRITE=yes: " \
       "it says what would be sent and sends queries only. For a product it would create, it first reads the supplier's listing again " \
       "where its last reading is too old for the starting stock (STOCK_SUPPLIER_MAX_AGE_HOURS). Options: PRODUCTS=12,15 (supplier product IDs; default for a dry run: " \
       "every product that is ready) LIMIT=20 BY=<your name> WRITE=yes CONFIRM=<the shop's domain> (really writes to that shop) " \
       "REPLACE_OWN_SKUS=yes (a SKU the import wrote itself gives way to the planned one) " \
       "ACTIVATE=yes (the run activates drafts the import created and that lack nothing, and does nothing else) " \
       "MAINTAIN=yes (the run writes the stock the stock rule wants, for products the import created their price, cost and " \
       "warehouse location, for those whose stock a person took over \"Released in China\" once their goods are in stock, and the discounts a person entered, the one way a price is lowered, and does nothing else; default for a dry run: every linked product)"
  task push: :environment do
    write = ENV["WRITE"].to_s.strip.downcase == "yes"
    by = ENV["BY"].to_s.strip.presence
    ids = ENV["PRODUCTS"].to_s.split(",").filter_map { |id| id.strip[/\A\d+\z/]&.to_i }
    limit = ENV["LIMIT"].to_s.match?(/\A\d+\z/) ? ENV["LIMIT"].to_i : 20
    domain = FeedSettings.shopify_shop_domain
    abort "Shopify is not configured. Nothing was sent. See docs/SHOPIFY.md." unless Shopify::Client.new.configured?
    # The scheduled run's name is no person's: a dry run under it would carry
    # the scheduled run's write, a write under it would pass for the run's.
    abort "BY names the scheduled run, which no person pushes under: BY=<your name>. Nothing was sent." if Imports::Automation.scheduled_name?(by)

    # Three things a person has to say for a write: who, which products, which shop.
    confirmation = Shopify::WriteConfirmation.new(by: by, products: ids, shop: ENV["CONFIRM"], domain: domain)
    if write
      case confirmation.missing
      when :name then abort "A write needs a name: BY=<your name>. Nothing was sent."
      when :products then abort "A write names its products: PRODUCTS=<supplier product IDs>. Nothing was sent."
      when :shop then abort "A write is confirmed with the shop's domain: CONFIRM=#{domain}. Nothing was sent."
      end
    end

    # A maintenance run is about products the shop has, whatever their state.
    maintain = ENV["MAINTAIN"].to_s.strip.downcase == "yes"
    scope = PreparedProduct.includes(:supplier_product).order(:id)
    scope = if ids.any? then scope.joins(:sources).where(prepared_product_sources: { product_id: ids }).distinct
    elsif maintain then scope.joins(:shop_product)
    else scope.in_state("ready")
    end
    products = scope.limit(limit).to_a
    abort "No prepared product was found#{ids.any? ? ' for these IDs' : (maintain ? ' that the shop has' : ' that is ready')}. Nothing was sent." if products.empty?

    # One of the four places a client that may write is built (the others
    # are ShopPushJob, Imports::Automation::Writer, the scheduled run's
    # drafts, stock and activations, and FranchisePushJob, the entry of one
    # franchise), and only for this run, once all three were said.
    confirmed = write && confirmation.confirmed?
    replace = ENV["REPLACE_OWN_SKUS"].to_s.strip.downcase == "yes"
    # An activation is a run of its own: it sends the status of a draft and nothing else.
    activate = ENV["ACTIVATE"].to_s.strip.downcase == "yes"
    abort "A run activates drafts or replaces SKUs, not both: ACTIVATE=yes or REPLACE_OWN_SKUS=yes. Nothing was sent." if activate && replace
    # A maintenance run is a run of its own as well.
    abort "A maintenance run neither activates drafts nor replaces SKUs: MAINTAIN=yes alone. Nothing was sent." if maintain && (activate || replace)
    push = Shopify::Push.new(
      by: by || "dry run", client: Shopify::Client.new(allow_mutations: confirmed), seal: Seal::Client.new(allow_writes: confirmed), write: confirmed,
      replace_own_skus: replace, activate: activate, maintain: maintain
    )
    pushes = products.map do |prepared|
      result = push.call(prepared)
      puts Shopify::PushReport.text(result, prepared), ""
      result
    rescue Imports::Busy => e
      puts "Prepared product #{prepared.id}: #{e.message}", ""
      nil
    end.compact

    puts pushes.map(&:status).tally.map { |status, count| "#{count} #{status}" }.join(", ").presence || "Nothing was done."
    puts confirmed ? "This was a WRITE to #{domain}." : "This was a dry run: nothing was changed in the shop. A write needs WRITE=yes CONFIRM=#{domain} BY=<your name> PRODUCTS=<IDs>#{' ACTIVATE=yes' if activate}#{' MAINTAIN=yes' if maintain}."
    puts "Everything that was#{' or would be' unless confirmed} sent: #{Shopify::PushReport.write(pushes)}" if pushes.any?
  end
end
