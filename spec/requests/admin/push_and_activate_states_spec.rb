require "rails_helper"

# "Push & activate" (#97), every way it ends, through the page: the POST of
# the button, the jobs it queues, and the page a person sees afterwards.
# Against the stand-in shop (spec/support/writable_shop.rb).
#
# Two things hold in every state it ends in, and in every state a person
# gets to by doing what the page says (#walk):
#
# * the page names what to do next, and every button it names is on it;
# * where the button is offered, a click is not refused: it changes the shop.
#
# An example sets a state up, says what the page shows of it, and walks on.
RSpec.describe "Push & activate, every way it ends", type: :request do
  include ShopifyHelpers

  def queue_adapter_for_test = ActiveJob::QueueAdapters::TestAdapter.new

  SHOP = ShopifyHelpers::SHOP
  READ_SHOP = "Read the shop (dry run)".freeze
  CHECK_STOCK = "Check stock and prices (dry run)".freeze
  CHECK_DRAFT = "Check the draft for activation (dry run)".freeze
  WRITE_STOCK = "Write the stock and prices…".freeze
  # The words of the button of the chain, and every other control a sentence names.
  CHAIN = [ "Push & activate", "Complete & activate", "Activate" ].freeze
  CONTROLS = (CHAIN + [ READ_SHOP, CHECK_STOCK, CHECK_DRAFT, WRITE_STOCK, "Step by step", "Read the shop's entries again", "Prepare again" ]).freeze
  # A button a sentence promises for later is not on the page yet.
  LATER = /"[^"]+" is offered/
  # The page's main action where a sentence sends a person to a dry run.
  MAIN = { read: READ_SHOP, stock: "Check stock and prices", check: "Check draft for activation" }.freeze
  DRY_RUNS = { READ_SHOP => {}, CHECK_STOCK => { maintain: "1" }, CHECK_DRAFT => { activate: "1" } }.freeze

  Shown = Struct.new(:outcome, :refusal, :form, :button, :main, :labels, :active, :latest, keyword_init: true) do
    def said = [ outcome, refusal ].compact
    def offered? = !form.nil?
  end

  let(:supplier) { create(:fnc_supplier) }
  let(:attributes) do
    {
      supplier: supplier, original_title: "Elden Ring Messmer the Impaler 1/6 Scale Statue", franchise: "Elden Ring",
      character: "Messmer the Impaler", studio: "Dragon Studio", scale: "1:6", edition_size: 199,
      release_date: Date.new(2027, 6, 30), release_date_precision: "day", variants: [ { full_price: BigDecimal("609.00") } ]
    }
  end
  let(:admin) { create(:admin_user, email: "anna@example.com", password: AdminHelpers::ADMIN_PASSWORD) }

  attr_reader :shop

  around do |example|
    with_env("SHOPIFY_SHOP_DOMAIN" => SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN, "SHOPIFY_ADMIN_PUSH_ENABLED" => "true", "SEAL_API_TOKEN" => nil) { example.run }
  end

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline
    sign_in_admin(admin)
  end

  after { travel_back }

  # --- the product, the shop and the page ------------------------------------------

  # A ready product whose listing was just read, the shop with its
  # references read, and Seal with its rule (seal: false: without a token).
  def prepared_in(seal: true)
    prepared = prepare(supplier_listing(**attributes)).prepared
    prepared.supplier_product.update_columns(last_scraped_at: Time.current, availability: "preorder", last_error: nil)
    @shop = WritableShop.new(self)
    if seal
      seal_with
      ENV["SEAL_API_TOKEN"] = SealHelpers::SEAL_TOKEN
    end
    Shopify::ReferenceSync.call(client: shopify_client)
    prepared.reload
  end

  # The product with a person's dry run of the push: "Push & activate" is offered.
  def read(**options)
    prepared = prepared_in(**options)
    press(prepared, READ_SHOP)
    prepared
  end

  # A draft a push from the command line created, complete: "Activate" is offered on that write.
  def drafted
    prepared = read
    Shopify::Push.new(by: admin.email, client: shopify_client(allow_mutations: true), seal: Seal::Client.new(token: SealHelpers::SEAL_TOKEN, allow_writes: true), write: true)
                 .call(prepared.reload)
    expect(prepared.reload.shop_pushes.last).to have_attributes(dry_run: false, action: "create", status: "done")
    travel 2.seconds
    prepared
  end

  def tab(prepared) = admin_product_preparation_path(prepared.supplier_product)
  def shop_path(prepared, action) = "/admin/products/#{prepared.supplier_product.id}/shop/#{action}"
  # The jobs of the shop, and those they queue (the dry run nobody clicked for).
  def jobs = 3.times { perform_enqueued_jobs(only: [ ShopPushJob, ShopPreviewJob ]) }
  def rows(prepared) = prepared.shop_pushes.order(:id).map { |push| "#{push.dry_run? ? 'dry' : 'write'}/#{push.action || '-'}/#{push.status}" }
  def sent = shop.mutations.map(&:first)

  # One of the page's three dry runs, by the words of its button.
  def press(prepared, button)
    post shop_path(prepared, "preview"), params: DRY_RUNS.fetch(button)
    jobs
  end

  # The page that confirms a write of the latest dry run ("Step by step").
  def confirm(prepared)
    post shop_path(prepared, "push"), params: { preview_id: prepared.reload.shop_pushes.order(:id).last.id, shop: SHOP }
    jobs
  end

  # The button "… & activate", with what its form carries.
  def click(prepared, state = shown(prepared))
    expect(state).to be_offered, "the button is not offered: #{state.said.inspect}"
    post shop_path(prepared, "push_and_activate"), params: state.form
    jobs
  end

  # What the page shows of the chain: its sentences, its button, and the
  # words of every control on it.
  def shown(prepared)
    get tab(prepared.reload)
    expect(response).to have_http_status(:ok)
    page = Nokogiri::HTML(response.body)
    form = page.at_css("#shop form#push-and-activate-form")
    Shown.new(
      outcome: page.at_css("#push-and-activate-outcome")&.text&.squish, refusal: page.at_css("#push-and-activate-refusal")&.text&.squish,
      form: form && form.css("input[type='hidden']").to_h { |field| [ field["name"], field["value"] ] }.slice("basis_id", "digest", "shop"),
      button: form&.at_css("button")&.text&.squish, main: page.at_css("button[form='main-action-form']")&.text&.squish, labels: page.css("button, a, summary, input[type='submit']").map { |node| (node["value"] || node.text).squish },
      active: ShopPush.latest_state(prepared)&.product_status == Shopify::ProductState::ACTIVE, latest: page.at_css("#latest-push")&.text&.squish
    )
  end

  # The controls a sentence tells a person to use now.
  def named(sentence) = sentence.gsub(LATER, "").scan(/"([^"]+)"/).flatten.select { |name| CONTROLS.include?(name) }.uniq

  def on_page?(state, name)
    return state.button.to_s.start_with?("#{name} in ") if CHAIN.include?(name)

    state.labels.any? { |label| label.start_with?(name) }
  end

  # The first of the two: the page says what to do next, in the words of a
  # control that is on it. (An active product needs no next step.)
  def expect_a_next_step(prepared)
    state = shown(prepared)
    return state if state.active

    state.said.each do |sentence|
      named(sentence).each { |name| expect(on_page?(state, name)).to be(true), "the page names \"#{name}\" and does not have it: #{sentence}" }
    end
    expect(state.offered? || state.said.flat_map { |sentence| named(sentence) }.any?).to be(true), "no next step on the page: #{state.said.inspect} (#{rows(prepared).last(3)})"
    # What the last run came to and why the button is not offered send a person to the same dry run.
    refusal = Shopify::PushAndActivate.offer(prepared).refusal
    if state.outcome && refusal && (first = Shopify::PushAndActivate.next_step(state.outcome))
      expect(Shopify::PushAndActivate.next_step(refusal)).to eq(first), "the outcome and the refusal name different dry runs: #{state.outcome} / #{refusal}"
    end
    # For a draft the page's main action is that dry run. (A blocked push links to what stands in the way, and a stock dry run to its write.)
    latest = prepared.shop_pushes.order(:id).last
    if prepared.shop_product && refusal && !latest.blocked? && !(latest.dry_run? && latest.maintenance?)
      expect(state.main).to eq(MAIN[Shopify::PushAndActivate.next_step(refusal)]), "the main action is #{state.main.inspect}, and the page says: #{refusal}"
    end
    state
  end

  # What a person does next by the page: the button where it is offered,
  # which must then change the shop; else the dry run, or the stock's
  # write, the sentence names. false where the page names none of them.
  def step_from(prepared, state)
    if state.offered?
      before = shop.mutations.size
      click(prepared, state)
      expect(shop.mutations.size).to be > before, "\"#{state.button}\" was offered and its click sent nothing: #{rows(prepared).last(3)} #{shown(prepared).said.inspect}"
      return true
    end

    names = state.said.reverse.flat_map { |sentence| named(sentence) }
    if names.include?(WRITE_STOCK) then confirm(prepared)
    elsif (dry_run = (DRY_RUNS.keys & names).first) then press(prepared, dry_run)
    else return false
    end
    true
  end

  # The second: from the state the product is in, a person does what the
  # page says, a few times over; both hold in every state on the way.
  # later: what time brings before the next step.
  def walk(prepared, steps: 4, later: nil)
    steps.times do
      state = expect_a_next_step(prepared)
      break if state.active

      travel 2.seconds
      later&.call
      step_from(prepared, state) or break
    end
    expect_a_next_step(prepared)
  end

  # "Push & activate" clicked once on the page as it is, after what the
  # block changed behind it; calm: what is over once the click was worked
  # off. Returns what the page shows then.
  def clicked(prepared, calm: nil)
    state = shown(prepared)
    yield if block_given?
    click(prepared, state)
    calm&.call
    travel 2.seconds
    shown(prepared)
  end

  # The n-th run of Shopify::Push from now on begins with the block.
  def at_run(number)
    runs = 0
    allow(Imports::Lock).to receive(:with_prepared_product).and_wrap_original do |original, *arguments, &block|
      yield if (runs += 1) == number
      original.call(*arguments, &block)
    end
  end

  # What happens after the POST and before the job looks at the product.
  def at_job
    allow(Shopify::PushAndActivate).to receive(:new).and_wrap_original do |original, *arguments, **options|
      yield
      original.call(*arguments, **options)
    end
  end

  def age(prepared) = ShopPush.where(id: prepared.shop_pushes.last.id).update_all(created_at: 31.minutes.ago)
  def failing(operation) = shop.respond(operation, status: 502, body: "")
  def working(*operations) = -> { operations.each { |operation| shop.respond(operation, nil) } }
  # Seal does not answer, whatever it is asked (seal_with: it does again).
  def seal_down(status: 502) = stub_request(:any, /\A#{Regexp.escape(SealHelpers::SEAL_BASE)}/).to_return(status: status, body: "")

  # --- a new product ------------------------------------------------------------------

  describe "of a new product" do
    it "creates and activates it" do
      prepared = read

      state = clicked(prepared)

      expect(rows(prepared).last(3)).to eq(%w[write/create/done dry/activate/planned write/activate/done])
      expect(state).to have_attributes(active: true, form: nil)
      expect(state.outcome).to start_with("Active in the shop")
      expect(walk(prepared)).to have_attributes(active: true)
    end

    it "ends where reading the shop again found something in the way" do
      prepared = read

      state = clicked(prepared) do
        age(prepared)
        shop.products["gid://shopify/Product/7001"] = shop_product(title: prepared.title)
      end

      expect(state.outcome).to start_with("Nothing was written: reading the shop again found something in the way (Title already in the shop)").and end_with("then read the shop (the button \"#{READ_SHOP}\").")
      expect(state).not_to be_offered
      expect(sent).to be_empty
      walk(prepared)
    end

    it "ends where reading the shop again noted a scope the shop has not granted, and the button waits for the scope" do
      prepared = read

      state = clicked(prepared) do
        age(prepared)
        shop.scopes.delete("write_publications")
      end

      expect(state.outcome).to start_with("Nothing was written: reading the shop again noted something the page had not shown (The app lacks a permission). The shop has not granted the app write_publications")
                           .and end_with("Once the shop granted them, read the shop (the button \"#{READ_SHOP}\").")
      expect(state).not_to be_offered
      expect(state.refusal).to be_nil
      walk(prepared)

      shop.scopes << "write_publications"
      expect(walk(prepared)).to have_attributes(active: true)
    end

    it "ends where the shop could not be read, and goes on once it can" do
      prepared = read

      state = clicked(prepared, calm: working("ExistingVariants")) do
        age(prepared)
        failing("ExistingVariants")
      end

      expect(state.outcome).to eq("Nothing was written: the shop could not be read (a request failed). #{Shopify::PushAndActivate::READ}")
      expect(state).not_to be_offered
      expect(walk(prepared)).to have_attributes(active: true)
    end

    it "is not offered where the app cannot assign the instalment plan, and says how that is done by hand" do
      prepared = read(seal: false)

      state = shown(prepared)

      expect(state).not_to be_offered
      expect(state.refusal).to include("The app cannot add everything the plan names, so the button would leave a draft it could not activate",
                                       "Seal is not configured (SEAL_API_TOKEN): \"Partial Payments\" has to be assigned by hand. " \
                                       "That is done in the shop's Seal Subscriptions app: add the product to the subscription rule of that name.",
                                       "Create the draft under \"Step by step\", settle that by hand, then read the shop (the button \"#{READ_SHOP}\").")
      # The push says so itself: the page shows what a step says.
      expect(state.latest).to include("selling plan: Seal is not configured (SEAL_API_TOKEN): \"Partial Payments\" has to be assigned by hand.")
      walk(prepared)

      # Created under "Step by step", it is a draft that lacks the plan: still no button.
      confirm(prepared)
      state = shown(prepared)
      expect(rows(prepared).last).to eq("write/create/incomplete")
      expect(state).not_to be_offered
      expect(state.refusal).to include("The draft lacks something the app does not add: Seal is not configured", "Settle that by hand, then read the shop (the button \"#{READ_SHOP}\")")
      walk(prepared)
      expect(shop.product["status"]).to eq("DRAFT")

      # A person assigns it in Seal; the next reading finds it in place, and the button is back.
      shop.join_group(shop.product["id"], SealHelpers::SEAL_GROUP)
      travel 2.seconds
      press(prepared, READ_SHOP)
      expect(shown(prepared)).to have_attributes(button: "Activate in #{SHOP}")
      expect(walk(prepared)).to have_attributes(active: true)
    end

    it "is not offered where Seal has no rule of the plan's name, and says what to look at in Seal" do
      prepared = prepared_in
      seal_with(name: "Another rule")
      press(prepared, READ_SHOP)

      state = expect_a_next_step(prepared)

      expect(state).not_to be_offered
      expect(state.refusal).to include("Seal has no rule, or more than one, with the name \"Partial Payments\": it has to be assigned by hand. That is done in the shop's Seal Subscriptions app: " \
                                       "see that exactly one subscription rule has that name, and add the product to it.")
      seal_with
      travel 2.seconds
      press(prepared, READ_SHOP)
      expect(walk(prepared)).to have_attributes(active: true)
    end

    it "is not offered on a dry run that could not ask Seal, and is once Seal answers" do
      prepared = prepared_in
      seal_down
      press(prepared, READ_SHOP)

      # Nothing stands in the way of the push, and what it would do about the instalment plan is not known.
      expect(rows(prepared).last).to eq("dry/create/planned")
      state = expect_a_next_step(prepared)
      expect(state).not_to be_offered
      expect(state.refusal).to end_with("The dry run could not find out everything a push would send (selling plan: Seal answered HTTP 502.). " \
                                        "Read the shop again (the button \"#{READ_SHOP}\"): once that dry run reads it all, the button is offered from it.")
      walk(prepared, steps: 2)
      expect(sent).to be_empty

      seal_with
      expect(walk(prepared)).to have_attributes(active: true)
    end

    it "says of a dry run that could not read the shop, or did not begin, that and not that the product changed" do
      prepared = read

      # Broken before it had a plan, and after it.
      { "ExistingVariants" => "dry/-/blocked", "PushScopes" => "dry/create/blocked" }.each do |operation, row|
        failing(operation)
        press(prepared, READ_SHOP)
        shop.respond(operation, nil)
        expect(rows(prepared).last).to eq(row)
        state = expect_a_next_step(prepared)
        expect(state).not_to be_offered
        expect(state.refusal).to end_with(Shopify::PushAndActivate::UNREADABLE)
      end
      # Another run held the product's lock.
      allow(Imports::Lock).to receive(:with_prepared_product).and_yield(false)
      press(prepared, READ_SHOP)
      allow(Imports::Lock).to receive(:with_prepared_product).and_call_original
      expect(expect_a_next_step(prepared).refusal).to include("The latest dry run read nothing: The product is being worked on right now.").and end_with(Shopify::PushAndActivate::READ)

      expect(walk(prepared)).to have_attributes(active: true)
    end

    it "ends before it creates anything where its own dry run could not ask Seal" do
      prepared = read

      state = clicked(prepared, calm: -> { seal_with }) do
        age(prepared)
        seal_down
      end

      expect(rows(prepared).last(2)).to eq(%w[dry/create/planned dry/create/planned])
      expect(sent).to be_empty
      expect(state.outcome).to start_with("Nothing was written. The dry run could not find out everything a push would send (selling plan: Seal answered HTTP 502.).")
      expect(state).not_to be_offered
      expect(walk(prepared)).to have_attributes(active: true)
    end

    it "does not offer \"Activate\" where Seal lists the product and the shop does not show the plan on it, until it does" do
      prepared = read
      # Seal takes the product into its rule, and its group in the shop does not get it.
      allow(shop).to receive(:join_group)

      state = clicked(prepared)

      expect(rows(prepared).last).to eq("write/create/incomplete")
      expect(state.outcome).to include("The shop did not show selling plan when the draft was read back")
      press(prepared, READ_SHOP)
      expect(prepared.reload.shop_pushes.last.steps.sole).to include("name" => "selling_plan", "status" => "ok", "operation" => "seal: nothing to do")
      state = expect_a_next_step(prepared)
      expect(state).not_to be_offered
      expect(state.refusal).to include("The draft lacks something the app does not add: Seal's rule lists the product already, and the shop does not show the instalment plan on it")
      walk(prepared, steps: 2)
      expect(shop.product["status"]).to eq("DRAFT")

      allow(shop).to receive(:join_group).and_call_original
      shop.join_group(shop.product["id"], SealHelpers::SEAL_GROUP)
      expect(walk(prepared)).to have_attributes(active: true)
    end

    it "leaves a draft whose category the shop did not keep, and sends to the check of the draft" do
      prepared = read

      state = clicked(prepared) { shop.lose_category! }

      expect(rows(prepared).last).to eq("write/create/incomplete")
      expect(state.outcome).to start_with("The product was created as a draft, not activated: the shop has other values than the plan")
                           .and end_with("check the draft again (the button \"#{CHECK_DRAFT}\"): where that dry run finds nothing in the way, \"Activate\" is offered from it.")
      expect(state).not_to be_offered
      # Reading the shop for a push compares nothing: it does not bring the button back.
      press(prepared, READ_SHOP)
      state = shown(prepared)
      expect(state).not_to be_offered
      expect(state.refusal).to include("The draft is not what the plan says: product.category", "check the draft again (the button \"#{CHECK_DRAFT}\")")
      walk(prepared)
      expect(shop.product["status"]).to eq("DRAFT")
    end

    it "leaves a draft whose starting stock the shop does not have, and activates it once the stock is written" do
      prepared = read

      state = clicked(prepared) { shop.lose_stock! }

      expect(rows(prepared).last).to eq("write/create/incomplete")
      expect(state.outcome).to start_with("The product was created as a draft, not activated: the starting stock of dragon-studio-messmer was not in the shop")
                           .and end_with("Read the shop's stock (the button \"#{CHECK_STOCK}\"): it reads each variant's number at the shop's location and says what the app would write.")
      expect(state).not_to be_offered

      # The shop has the variant at its location with nothing: the app writes it.
      shop.stock!(prepared.variants.sole.sku, 0)
      travel 2.seconds
      press(prepared, CHECK_STOCK)
      state = expect_a_next_step(prepared)
      expect(state.refusal).to include("activated now, it could be visible without that stock. The stock dry run below would write it: confirm it with \"#{WRITE_STOCK}\" under \"Step by step\".")
      expect(walk(prepared)).to have_attributes(active: true)
      expect(rows(prepared)).to include("write/maintain/done")
    end

    it "does not activate with the stock of a variant the new product was read back without" do
      attributes[:variants] = [ { variant_key: "regular", name: "Regular", options: { "Edition" => "Regular" }, full_price: BigDecimal("300") },
                                { variant_key: "naughty", name: "Naughty", options: { "Edition" => "Naughty" }, full_price: BigDecimal("520") } ]
      # The shop's editions are read before the product is prepared.
      store_shop_values(editions: %w[Regular Naughty])
      prepared = read
      expect(prepared).to have_attributes(state: "ready")
      last = nil
      clicked(prepared) do
        shop.on("CreateProduct") do
          last = shop.product["variants"]["nodes"].last
          @kept = last.slice("sku", "selectedOptions")
          last.merge!("sku" => nil, "stock" => [], "selectedOptions" => [ { "name" => "Edition", "value" => "Something else" } ])
        end
      end
      expect(prepared.shop_pushes.written.find_by!(action: "create").notes.map { |note| note["code"] }).to include("variant_not_in_shop")

      # A person gives the variant its name back, and nobody its stock.
      last.merge!(@kept)
      travel 2.seconds
      press(prepared, READ_SHOP)

      state = expect_a_next_step(prepared)
      expect(state).not_to be_offered
      expect(state.refusal).to include("could be visible without that stock").and include(CHECK_STOCK)
      walk(prepared)
      expect(shop.product["status"]).to eq("DRAFT").or eq("ACTIVE")
      stated = shop.product["variants"]["nodes"].map { |node| Array(node["stock"]).sum { |row| row["quantity"] } }
      expect(stated).to all(be_positive) if shop.product["status"] == "ACTIVE"
    end

    # The ledger has both numbers, the lost one and the one written for it. What counts is the last.
    { "is too old to say what the supplier delivers" => proc { travel 4.days },
      "failed" => proc { |listing| listing.update_columns(last_error: { "class" => "Http::StatusError" }) } }.each do |what, change|
      it "takes a lost starting stock that was written again for in place, also once the reading of the listing #{what}" do
        prepared = read
        clicked(prepared) { shop.lose_stock! }
        shop.stock!(prepared.variants.sole.sku, 0)
        travel 2.seconds
        press(prepared, CHECK_STOCK)
        confirm(prepared)
        expect(prepared.shop_product.shop_variants.sole.stock_entries.order(:id).pluck(:quantity_after)).to eq([ 2, 2 ])
        travel 2.seconds
        instance_exec(prepared.supplier_product, &change)

        press(prepared, READ_SHOP)

        expect(shown(prepared)).to have_attributes(button: "Activate in #{SHOP}", refusal: nil)
        expect(walk(prepared)).to have_attributes(active: true)
      end
    end

    it "says what to do in Shopify where the app cannot write the lost stock, and takes the number a person put there" do
      prepared = read
      clicked(prepared) { shop.lose_stock! }

      # The shop keeps no stock of the variant at its location: a stock dry run plans nothing.
      press(prepared, CHECK_STOCK)
      state = expect_a_next_step(prepared)
      expect(state).not_to be_offered
      expect(state.refusal).to include("The app writes no stock for dragon-studio-messmer (the shop states no number at its location, the import put 2 there) now",
                                       "Set the number in Shopify, in the variant's inventory at the shop's location, then read the stock again (the button \"#{CHECK_STOCK}\").")
      expect(state.labels).not_to include(a_string_starting_with(WRITE_STOCK))
      walk(prepared, steps: 2)
      expect(shop.product["status"]).to eq("DRAFT")

      # A person stocks it there: the next reading of the stock shows the number, and that is enough.
      shop.stock!(prepared.variants.sole.sku, 2)
      travel 2.seconds
      press(prepared, CHECK_STOCK)
      expect(shown(prepared).refusal).to include("The latest push is a maintenance run").and include(READ_SHOP)
      expect(walk(prepared)).to have_attributes(active: true)
      expect(sent).not_to include("SetStock")
    end

    it "does not take a maintenance run that wrote a price alone for the stock" do
      prepared = read
      clicked(prepared) { shop.lose_stock! }
      shop.product["variants"]["nodes"].first["price"] = "1.00"
      press(prepared, CHECK_STOCK)
      confirm(prepared)

      # The run raised the price and read back done; of the stock the shop stated nothing.
      expect(prepared.reload.shop_pushes.last).to have_attributes(dry_run: false, action: "maintain", status: "done")
      expect(sent.last).to eq("UpdateVariants")
      state = expect_a_next_step(prepared)
      expect(state).not_to be_offered
      expect(state.refusal).to include("The starting stock of dragon-studio-messmer was not in the shop when the new product was read back", "Read the shop's stock (the button \"#{CHECK_STOCK}\")")
      walk(prepared, steps: 2)
      expect(shop.product["status"]).to eq("DRAFT")
    end

    it "counts a starting stock as lost where the new product could not be read back" do
      prepared = read

      state = clicked(prepared, calm: working("ProductState")) do
        shop.lose_stock!
        shop.on("Publish") { failing("ProductState") }
      end

      # Everything the push sent was accepted: no request is in doubt, and nothing was read back.
      expect(rows(prepared).last).to eq("write/create/failed")
      expect(state.outcome).to eq("The product was created as a draft, not activated: it could not be read back (a request that only reads failed), " \
                                  "so its starting stock is not known to be in the shop. #{Shopify::PushAndActivate::STOCK_READ}")
      expect(Shopify::PushAndActivate.doubt(prepared)).to be_nil
      # Reading the shop for a push says nothing of the stock: the button stays away.
      press(prepared, READ_SHOP)
      state = shown(prepared)
      expect(state).not_to be_offered
      expect(state.refusal).to start_with("“Push & activate” is not offered. The new product could not be read back after it was created, so its starting stock is not known to be in the shop")
                           .and end_with("Read the shop's stock (the button \"#{CHECK_STOCK}\"): it reads each variant's number at the shop's location and says what the app would write.")
      walk(prepared, steps: 3)
      expect(shop.product["status"]).to eq("DRAFT")
    end

    it "counts a starting stock as lost where the push was stopped right after it created the product" do
      prepared = read

      # The shop does not show the product it has just created yet: the push stops, and compared nothing.
      state = clicked(prepared, calm: working("ProductState")) do
        shop.lose_stock!
        shop.on("CreateProduct") { shop.respond("ProductState", shopify_ok({ "product" => nil })) }
      end

      expect(rows(prepared).last).to eq("write/create/blocked")
      expect(state.outcome).to start_with("The product was created as a draft, not activated: it could not be read back (the push was stopped")
                           .and end_with("so its starting stock is not known to be in the shop. #{Shopify::PushAndActivate::STOCK_READ}")
      press(prepared, READ_SHOP)
      state = expect_a_next_step(prepared)
      expect(state).not_to be_offered
      expect(state.refusal).to include(Shopify::PushAndActivate::UNVERIFIED)
      walk(prepared, steps: 3)
      expect(shop.product["status"]).to eq("DRAFT")

      shop.stock!(prepared.variants.sole.sku, 2)
      expect(walk(prepared, steps: 6)).to have_attributes(active: true)
    end

    it "sends to the stock's dry run again where that one could not read the stock" do
      prepared = read
      clicked(prepared) { shop.lose_stock! }
      failing("StockLevels")
      press(prepared, CHECK_STOCK)
      shop.respond("StockLevels", nil)

      expect(rows(prepared).last).to eq("dry/maintain/blocked")
      state = expect_a_next_step(prepared)
      # It says nothing of what the app would write: nobody is told to set the number by hand.
      expect(state.refusal).to end_with("activated now, it could be visible without that stock. #{Shopify::PushAndActivate::STOCK_READ}")
    end

    it "leaves a draft with an image the shop gave up on" do
      prepared = read

      state = clicked(prepared) { shop.images_arrive("FAILED") }

      expect(state.outcome).to eq("The product was created as a draft, not activated: the shop could not process one of its images. #{Shopify::PushAndActivate::IMAGE_NEXT}")
      expect(state).not_to be_offered
      walk(prepared)
      expect(shop.product["status"]).to eq("DRAFT")
    end

    it "ends at images the shop is still processing, and \"Activate\" activates once they are ready" do
      prepared = read

      state = clicked(prepared) { shop.images_arrive("PROCESSING") }

      expect(rows(prepared).last(2)).to eq(%w[write/create/incomplete dry/activate/blocked])
      expect(state.outcome).to eq("The product was created as a draft. The draft was not activated: the shop is still processing its images. Click \"Activate\" in a minute.")
      expect(state).to have_attributes(button: "Activate in #{SHOP}")
      ready = -> { shop.product["media"].each { |image| image["status"] = "READY" } }
      expect(walk(prepared, later: ready)).to have_attributes(active: true)
    end

    it "leaves a draft the shop did not show in a sales channel, and does not send the same a second time" do
      prepared = read

      state = clicked(prepared) { shop.forget("Publish") }

      expect(rows(prepared).last).to eq("write/create/incomplete")
      expect(state.outcome).to start_with("The product was created as a draft, not activated. The shop did not show publication when the draft was read back, although the push sent it.")
                           .and include("Read the shop (the button \"#{READ_SHOP}\")")
      expect(state).not_to be_offered

      press(prepared, READ_SHOP)
      state = expect_a_next_step(prepared)
      expect(state).not_to be_offered
      expect(state.refusal).to include("The last write sent sales channels, and the shop did not show it when the draft was read back; this dry run would send the same again.",
                                       "Add it in the shop by hand, then read the shop (the button \"#{READ_SHOP}\")")
      published = sent.count("Publish")
      walk(prepared)
      expect(sent.count("Publish")).to eq(published)

      # Published in the shop by hand, the draft lacks nothing.
      shop.product["resourcePublicationsV2"]["nodes"] = Shopify::ProductPlan.call(prepared.reload).publications.map { |channel| { "isPublished" => false, "publication" => { "id" => channel["id"] } } }
      expect(walk(prepared)).to have_attributes(active: true)
    end

    it "does not send the same translations a second time where the shop did not keep them" do
      prepared = read

      clicked(prepared) { shop.forget("RegisterTranslations") }

      expect(rows(prepared).last).to eq("write/create/incomplete")
      press(prepared, READ_SHOP)
      state = expect_a_next_step(prepared)
      expect(prepared.reload.shop_pushes.last.steps).to match([ a_hash_including("name" => "translations", "status" => "planned") ])
      expect(state).not_to be_offered
      expect(state.refusal).to include("The last write sent translations, and the shop did not show it when the draft was read back")
      registered = sent.count("RegisterTranslations")
      walk(prepared)
      expect(sent.count("RegisterTranslations")).to eq(registered)
      expect(shop.product["status"]).to eq("DRAFT")
    end

    it "ends before the activation where the switch was turned off meanwhile" do
      prepared = read

      state = clicked(prepared, calm: -> { ENV["SHOPIFY_ADMIN_PUSH_ENABLED"] = "true" }) { shop.on("CreateProduct") { ENV["SHOPIFY_ADMIN_PUSH_ENABLED"] = "false" } }

      expect(rows(prepared).last(3)).to eq(%w[write/create/done dry/activate/planned write/-/blocked])
      expect(state.outcome).to include("The product was created as a draft and is not activated.").and end_with(Shopify::PushAndActivate::RELEASE)
      expect(walk(prepared)).to have_attributes(active: true)
    end

    it "sends nothing where the click is taken up too late" do
      prepared = read
      state = shown(prepared)
      post shop_path(prepared, "push_and_activate"), params: state.form
      travel 11.minutes
      jobs

      state = shown(prepared)

      expect(rows(prepared).last).to eq("write/-/blocked")
      expect(state.outcome).to include("was not taken up within 10 minutes", "Nothing was sent.").and end_with(Shopify::PushAndActivate::READ)
      expect(sent).to be_empty
      expect(walk(prepared)).to have_attributes(active: true)
    end

    it "says of a write that was stopped before its plan that nothing was sent" do
      prepared = read

      state = clicked(prepared) do
        at_run(1) { ShopPush.refused!(prepared, by: "bert@example.com", dry_run: true, code: "product_busy", detail: "Nothing was read.") }
      end

      expect(prepared.shop_pushes.last).to have_attributes(dry_run: false, action: nil, status: "blocked")
      expect(state.outcome).to eq("Nothing was sent: the write was stopped before it sent anything. There is a newer dry run or push of this product. Use the latest one. " \
                                  "#{Shopify::PushAndActivate::READ}")
      expect(sent).to be_empty
      expect(walk(prepared)).to have_attributes(active: true)
    end

    it "says of an activation that was stopped before its plan what became of the draft" do
      prepared = read

      state = clicked(prepared) do
        at_run(3) { ShopPush.refused!(prepared, by: "bert@example.com", dry_run: true, code: "product_busy", detail: "Nothing was read.") }
      end

      expect(prepared.shop_pushes.last).to have_attributes(dry_run: false, action: nil, status: "blocked")
      expect(state.outcome).to eq("The product was created as a draft, not activated: its activation was stopped before it sent anything. " \
                                  "There is a newer dry run or push of this product. Use the latest one. #{Shopify::PushAndActivate::READ}")
      expect(shop.product["status"]).to eq("DRAFT")
      expect(walk(prepared)).to have_attributes(active: true)
    end

    it "is no doubt where a request that only reads failed before anything was sent" do
      prepared = read

      state = clicked(prepared, calm: working("PushScopes")) { at_run(1) { failing("PushScopes") } }

      expect(rows(prepared).last).to eq("write/create/failed")
      expect(sent).to be_empty
      expect(state.outcome).to eq("Nothing was written: the shop could not be read (a request that only reads failed), and nothing was sent. #{Shopify::PushAndActivate::READ}")
      expect(Shopify::PushAndActivate.doubt(prepared)).to be_nil
      expect(walk(prepared)).to have_attributes(active: true)
    end

    it "says which later request the shop refused, of a product that was read back" do
      prepared = read
      state = clicked(prepared, calm: -> { shop.accept("RegisterTranslations") }) { shop.refuse("RegisterTranslations", "No") }

      expect(rows(prepared).last).to eq("write/create/failed")
      expect(state.outcome).to eq("The product was created as a draft, not activated: translations did not go through (No). Settle what it names, then read the shop (the button \"#{READ_SHOP}\").")
      expect(walk(prepared)).to have_attributes(active: true)
    end

    it "is no doubt where the shop refused the product, and says what the shop said" do
      prepared = read

      state = clicked(prepared, calm: -> { shop.accept("CreateProduct") }) { shop.refuse("CreateProduct", "Title is invalid") }

      expect(rows(prepared).last).to eq("write/create/failed")
      expect(state.outcome).to eq("Nothing was written: create product did not go through (Title is invalid). Settle what it names, then read the shop (the button \"#{READ_SHOP}\").")
      expect(Shopify::PushAndActivate.doubt(prepared)).to be_nil
      expect(walk(prepared)).to have_attributes(active: true)
    end

    it "is a doubt where the request that creates the product has no known answer" do
      prepared = read

      state = clicked(prepared, calm: working("CreateProduct")) { failing("CreateProduct") }

      expect(rows(prepared).last).to eq("write/create/failed")
      expect(state.outcome).to eq("The request that creates the product failed, or its outcome is not known: the product may be in the shop or not. #{Shopify::PushAndActivate::LOOK}")
      expect(Shopify::PushAndActivate.doubt(prepared)).to be_present
      expect(state).not_to be_offered
      # The dry run a person asks for lifts it, and the button is back.
      expect(walk(prepared)).to have_attributes(active: true)
    end

    it "is a doubt where a later request of the push has no known answer" do
      prepared = read

      state = clicked(prepared, calm: working("Publish")) { failing("Publish") }

      expect(rows(prepared).last).to eq("write/create/failed")
      expect(state.outcome).to eq("The product was created as a draft, and a later request of the push (sales channels) failed or has no known outcome. #{Shopify::PushAndActivate::LOOK}")
      expect(Shopify::PushAndActivate.doubt(prepared)).to be_present
      expect(walk(prepared)).to have_attributes(active: true)
    end

    it "is a doubt where the request that activates has no known answer" do
      prepared = read

      state = clicked(prepared, calm: working("UpdateProduct")) { shop.on("Publish") { failing("UpdateProduct") } }

      expect(rows(prepared).last(2)).to eq(%w[dry/activate/planned write/activate/failed])
      expect(state.outcome).to eq("The product was created as a draft. The request that activates the draft failed, or its outcome is not known. #{Shopify::PushAndActivate::LOOK}")
      expect(Shopify::PushAndActivate.doubt(prepared)).to be_present
      expect(walk(prepared)).to have_attributes(active: true)
    end

    it "is no doubt where the draft could not be read before its status was sent" do
      prepared = read

      state = clicked(prepared, calm: working("ProductState")) { at_run(3) { failing("ProductState") } }

      expect(rows(prepared).last(2)).to eq(%w[dry/activate/planned write/activate/failed])
      expect(state.outcome).to eq("The product was created as a draft. The draft was not activated: the shop could not be read before the status was sent " \
                                  "(a request that only reads failed), so nothing was sent. #{Shopify::PushAndActivate::READ}")
      expect(Shopify::PushAndActivate.doubt(prepared)).to be_nil
      expect(sent.count("UpdateProduct")).to eq(1)
      expect(walk(prepared)).to have_attributes(active: true)
    end

    it "says where the shop took the status and the product could not be read back, and is no doubt" do
      prepared = read

      state = clicked(prepared, calm: working("ProductState")) do
        shop.on("UpdateProduct") { |variables| failing("ProductState") if variables.dig("product", "status") }
      end

      expect(rows(prepared).last).to eq("write/activate/failed")
      expect(state.outcome).to eq("The product was created as a draft. The status was sent and the shop accepted it, and reading the product back failed. " \
                                  "Read the shop (the button \"#{READ_SHOP}\"): it says whether the product is active.")
      expect(Shopify::PushAndActivate.doubt(prepared)).to be_nil
      walk(prepared, steps: 1)
      expect(shown(prepared)).to have_attributes(active: true, form: nil)
    end

    it "says what the shop said where it refused the status, and is no doubt" do
      prepared = read

      state = clicked(prepared, calm: -> { shop.accept("UpdateProduct") }) { shop.on("Publish") { shop.refuse("UpdateProduct", "Not now") } }

      expect(rows(prepared).last).to eq("write/activate/failed")
      expect(state.outcome).to eq("The product was created as a draft. The draft was not activated: the shop refused the status (Not now). #{Shopify::PushAndActivate::READ}")
      expect(Shopify::PushAndActivate.doubt(prepared)).to be_nil
      expect(walk(prepared)).to have_attributes(active: true)
    end

    it "says once why it ended where that still keeps the button away" do
      prepared = read

      state = clicked(prepared) { at_job { prepared.update_columns(run_requested_at: Time.current) } }

      expect(rows(prepared).last).to eq("write/-/blocked")
      expect(state.outcome).to eq("Nothing was sent. #{Shopify::PushAndActivate::BEING_PREPARED}")
      expect(state).to have_attributes(form: nil, refusal: nil)
    end

    it "says where the status was sent and the product did not read back as active" do
      prepared = read

      state = clicked(prepared) { shop.on("Publish") { shop.forget("UpdateProduct") } }

      expect(rows(prepared).last).to eq("write/activate/incomplete")
      expect(state.outcome).to eq("The product was created as a draft. The status was sent, and the shop's product did not read back as active. #{Shopify::PushAndActivate::LOOK}")
      walk(prepared, steps: 2)
    end

    it "is a doubt where the job was stopped during a write" do
      prepared = read
      state = shown(prepared)
      shop.on("CreateProduct") { raise SignalException, "TERM" }
      post shop_path(prepared, "push_and_activate"), params: state.form
      expect { jobs }.to raise_error(SignalException)
      shop.on("CreateProduct") { nil }
      travel 11.minutes

      state = shown(prepared)

      expect(Shopify::PushAndActivate.doubt(prepared)).to be_present
      expect(state).not_to be_offered
      expect(state.refusal).to eq(Shopify::PushAndActivate::DOUBT)
      walk(prepared, steps: 1)
    end

    context "of a studio the shop does not have" do
      before { attributes[:studio] = "Brand New Studio" }

      it "names the studio the shop refused, and is no doubt" do
        prepared = read

        state = clicked(prepared) { shop.refuse("CreateEntry", "Name is taken") }

        expect(rows(prepared).last).to eq("write/create/failed")
        expect(sent).to eq(%w[CreateEntry])
        expect(state.outcome).to eq("Nothing was written: the shop refused to create the studio's entry \"Brand New Studio\" (Name is taken). Create it in the shop by hand. " \
                                    "#{Shopify::PushAndActivate::ENTRY_NEXT}")
        expect(Shopify::PushAndActivate.doubt(prepared)).to be_nil
        expect(state.latest).to include("create entry: Name is taken")
        walk(prepared, steps: 1)
      end

      it "says what the entry needs where it needs more than a name, and that nothing was sent" do
        prepared = read

        state = clicked(prepared) { shop.required_fields = %w[collection] }

        expect(sent).to be_empty
        expect(state.outcome).to eq("Nothing was written: A vendor_manufacturer entry needs more than a name (collection): create \"Brand New Studio\" in the shop. " \
                                    "#{Shopify::PushAndActivate::ENTRY_NEXT}")
        expect(Shopify::PushAndActivate.doubt(prepared)).to be_nil
        # The next reading finds the same, and says the same.
        press(prepared, READ_SHOP)
        state = expect_a_next_step(prepared)
        expect(state).not_to be_offered
        expect(state.refusal).to include("A vendor_manufacturer entry needs more than a name (collection): create \"Brand New Studio\" in the shop.", "Read the shop's entries again")
        walk(prepared, steps: 2)
        expect(sent).to be_empty
      end
    end
  end

  # --- a draft the import created -------------------------------------------------------

  describe "of a draft" do
    it "activates it" do
      prepared = drafted

      state = shown(prepared)
      expect(state).to have_attributes(button: "Activate in #{SHOP}")
      state = clicked(prepared)

      expect(rows(prepared).last(3)).to eq(%w[dry/complete/planned dry/activate/planned write/activate/done])
      expect(state).to have_attributes(active: true)
      expect(sent.last).to eq("UpdateProduct")
    end

    it "adds nothing behind \"Activate\": where the draft lacks something by now, it ends, and \"Complete & activate\" shows what it would send" do
      prepared = drafted
      shop.product["media"] = []
      shop.product["mediaCount"] = { "count" => 0 }
      shop.product["resourcePublicationsV2"]["nodes"].clear
      before = sent.size

      state = clicked(prepared)

      expect(rows(prepared).last).to eq("dry/complete/planned")
      expect(sent.size).to eq(before)
      expect(shop.product).to include("status" => "DRAFT")
      expect(state.outcome).to eq("Nothing was written: reading the shop again planned a step the page had not shown (images, sales channels). " \
                                  "The button now rests on this dry run, which shows what it would send: click it if that is right.")
      expect(state).to have_attributes(button: "Complete & activate in #{SHOP}")
      expect(state.latest).to include("images: planned", "sales channels: planned")
      expect(walk(prepared)).to have_attributes(active: true)
      expect(sent.last(3)).to eq(%w[UpdateProduct Publish UpdateProduct])
    end

    it "ends at a value of the draft that differs from the plan, and only the check of the draft brings the button back" do
      prepared = drafted
      shop.product["variants"]["nodes"].first["price"] = "1.00"

      state = clicked(prepared)

      expect(rows(prepared).last(2)).to eq(%w[dry/complete/planned dry/activate/blocked])
      expect(state.outcome).to start_with("The draft was not activated: it is not what the plan says, and the push below names what differs.")
                           .and end_with("check the draft again (the button \"#{CHECK_DRAFT}\"): where that dry run finds nothing in the way, \"Activate\" is offered from it.")
      expect(state).not_to be_offered
      travel 2.seconds
      press(prepared, READ_SHOP)
      state = expect_a_next_step(prepared)
      expect(state).not_to be_offered
      expect(state.refusal).to include("The draft is not what the plan says in variant.price", "Once that is settled, check the draft again (the button \"#{CHECK_DRAFT}\")")
      walk(prepared)
      expect(shop.product["status"]).to eq("DRAFT")

      # Settled in the shop, the check finds nothing, and "Activate" rests on it.
      shop.product["variants"]["nodes"].first["price"] = prepared.variants.sole.price_eur.to_s
      travel 2.seconds
      press(prepared, CHECK_DRAFT)
      expect(shown(prepared)).to have_attributes(button: "Activate in #{SHOP}")
      expect(walk(prepared)).to have_attributes(active: true)
    end

    # The dry run of the activation is the person's own: the write is the first to read the draft again.
    it "sends to the check of the draft where a value changed after a person's check, and to nothing that does not bring the button back" do
      prepared = drafted
      press(prepared, CHECK_DRAFT)
      shop.product["title"] = "Another title"
      travel 2.seconds

      state = clicked(prepared)

      expect(rows(prepared).last).to eq("write/activate/blocked")
      expect(state.outcome).to start_with("The draft was not activated: the run was stopped before it sent the status.")
                           .and end_with("Once that is settled, #{Shopify::PushAndActivate::CHECK}")
      expect_a_next_step(prepared)
      walk(prepared, steps: 2)
      expect(shop.product["status"]).to eq("DRAFT")

      shop.product["title"] = prepared.reload.title
      travel 2.seconds
      press(prepared, CHECK_DRAFT)
      expect(walk(prepared)).to have_attributes(active: true)
    end

    it "says that the status comes first where a person archived the product after a check of the draft" do
      prepared = drafted
      press(prepared, CHECK_DRAFT)
      shop.product["status"] = "ARCHIVED"
      travel 2.seconds

      state = clicked(prepared)

      expect(state.outcome).to end_with("set it back to a draft in the shop, then read the shop (the button \"#{READ_SHOP}\").")
      expect_a_next_step(prepared)
      shop.product["status"] = "DRAFT"
      travel 2.seconds
      press(prepared, READ_SHOP)
      expect(walk(prepared)).to have_attributes(active: true)
    end

    it "ends at a product a person archived" do
      prepared = drafted
      shop.product["status"] = "ARCHIVED"

      state = clicked(prepared)

      expect(state.outcome).to start_with("The draft was not activated: reading it again found something in the way (Not a draft)")
      expect(state).not_to be_offered
      walk(prepared, steps: 2)
      expect(shop.product["status"]).to eq("ARCHIVED")
    end

    it "is not offered while Seal cannot be asked about a draft that lacks the instalment plan: its activation would be refused" do
      prepared = drafted
      shop.product["sellingPlanGroups"]["nodes"].clear
      seal_down(status: 401)
      press(prepared, READ_SHOP)

      state = expect_a_next_step(prepared)

      expect(rows(prepared).last).to eq("dry/complete/planned")
      expect(state).not_to be_offered
      expect(state.refusal).to include("could not find out everything a push would send (selling plan: Seal rejected the token (HTTP 401).)")
      walk(prepared, steps: 2)
      expect(shop.product["status"]).to eq("DRAFT")
    end

    it "leads from a stock dry run to its write, as the main action and in the section" do
      prepared = drafted
      shop.stock!(prepared.variants.sole.sku, 5)
      press(prepared, CHECK_STOCK)

      expect(shown(prepared)).to have_attributes(refusal: end_with(Shopify::PushAndActivate::OTHER_KIND), main: nil)
      expect(Nokogiri::HTML(response.body).css("a").map { |link| link.text.squish }.count(WRITE_STOCK)).to eq(2)
    end

    it "says after a push step by step that Seal has the product and the shop does not show the plan, and only then" do
      prepared = drafted
      lose = lambda do
        shop.product["sellingPlanGroups"]["nodes"].clear
        shop.product["resourcePublicationsV2"]["nodes"].clear
        travel 2.seconds
        press(prepared, READ_SHOP)
      end

      # The push adds the channels; for the instalment plan it has nothing to send, and the shop does not show it.
      lose.call
      confirm(prepared)
      expect(rows(prepared).last).to eq("write/complete/incomplete")
      expect(shown(prepared).refusal).to include("The draft lacks something the app does not add: #{Shopify::PushAndActivate::LISTED}")

      # The shop shows it by the time the push reads the draft back: nothing is left to do by hand.
      lose.call
      shop.on("Publish") { shop.join_group(shop.product["id"], SealHelpers::SEAL_GROUP) }
      confirm(prepared)
      written = prepared.shop_pushes.written.order(:id).last
      expect(written).to have_attributes(action: "complete", status: "done")
      expect(written.steps.last).to include("name" => "selling_plan", "operation" => "seal: nothing to do")
      expect(Shopify::PushAndActivate.by_hand(written)).to be_empty
      expect(shown(prepared)).to have_attributes(button: "Activate in #{SHOP}")
    end

    it "is not offered for a draft whose variant a person deleted in the shop, and names it" do
      prepared = drafted
      shop.product["variants"]["nodes"].clear
      press(prepared, READ_SHOP)

      state = expect_a_next_step(prepared)

      expect(state).not_to be_offered
      expect(state.refusal).to include("The draft lacks something the app does not add: Variant ", "was not found among the 0 variants of the shop's product")
      walk(prepared, steps: 2)
      expect(shop.product["status"]).to eq("DRAFT")
    end

    it "sends nothing where a person activated it meanwhile" do
      prepared = drafted
      shop.product["status"] = "ACTIVE"
      before = sent.size

      state = clicked(prepared)

      expect(state.outcome).to eq("The shop's product is active already: nothing was sent, and there is nothing to do.")
      expect(state).to have_attributes(active: true, form: nil)
      expect(sent.size).to eq(before)
    end

    it "ends where the draft could not be read for its activation, and goes on once it can" do
      prepared = drafted

      state = clicked(prepared, calm: working("ProductState")) { at_run(2) { failing("ProductState") } }

      expect(state.outcome).to eq("The draft was not activated: the shop could not be read for it (a request failed). #{Shopify::PushAndActivate::READ}")
      expect(walk(prepared)).to have_attributes(active: true)
    end

    it "ends where the activation's dry run noted a scope the shop has not granted" do
      prepared = drafted

      state = clicked(prepared) { at_run(2) { shop.scopes.delete("write_products") } }

      expect(rows(prepared).last).to eq("dry/activate/planned")
      expect(state.outcome).to start_with("The draft was not activated: reading it again noted something the page had not shown (The app lacks a permission). The shop has not granted the app write_products")
      expect(state).not_to be_offered
      walk(prepared, steps: 2)
      expect(shop.product["status"]).to eq("DRAFT")
    end

    it "is no doubt where a completing write could not read the draft before it sent anything" do
      prepared = drafted
      shop.product["resourcePublicationsV2"]["nodes"].clear
      travel 2.seconds
      press(prepared, READ_SHOP)
      before = sent.size

      state = clicked(prepared, calm: working("ProductState")) { at_run(1) { failing("ProductState") } }

      expect(rows(prepared).last).to eq("write/complete/failed")
      expect(sent.size).to eq(before)
      expect(state.outcome).to eq("Nothing was written: the shop could not be read (a request that only reads failed), and nothing was sent. #{Shopify::PushAndActivate::READ}")
      expect(Shopify::PushAndActivate.doubt(prepared)).to be_nil
      expect(walk(prepared)).to have_attributes(active: true)
    end
  end
end
