require "rails_helper"

# Every form of a product's page posts what it posted (#77, PR 4): the
# redesign arranges the page, its forms are today's. The list below was
# written from the views of main before the files it reads were rebuilt:
# rows 1 to 21 and 35 to 39 of the plan's section 3 before PR 4a, and rows
# 22 to 34 (the shop's links and statues, the stock, the purchases, the
# discounts, the successor panel and the page that confirms a write) before
# PR 4b, in a commit of their own that changed nothing else. A form that is
# new, gone or changed fails it; a form shown twice (a main action beside the
# title and the same button in its section) is one entry.
#
# Do not change this list to make a rebuild pass: a red line here is a bug in
# the rebuild.
RSpec.describe "The forms of a product's page", type: :request do
  include ShopifyHelpers

  def queue_adapter_for_test = ActiveJob::QueueAdapters::TestAdapter.new

  let(:supplier) { create(:fnc_supplier) }
  let(:admin) { create(:admin_user, password: AdminHelpers::ADMIN_PASSWORD) }
  let(:attributes) do
    {
      supplier: supplier, original_title: "Elden Ring Messmer the Impaler 1/6 Scale Statue", franchise: "Elden Ring",
      character: "Messmer the Impaler", studio: "Dragon Studio", scale: "1:6", edition_size: 199,
      release_date: Date.new(2027, 6, 30), release_date_precision: "day"
    }
  end
  let(:configured) { { "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN } }

  # The rows as main's views wrote them: the method, the path with its query,
  # the names of the controls (inside the form and those that name it with
  # form=; a named button also with its value; the request's token aside),
  # and the question a person confirms. :id is the listing, :image_id an
  # image, :variant_id a variant, :shop_product a product of the shop,
  # :shop_variant a variant of the shop the import has paired, :purchase_id a
  # purchase and :candidate_id a proposal of a successor listing.
  # New with #117, part 3: with each letter a field per other language, and what the page showed in it.
  LINE_TRANSLATIONS = %w[version_line_translations version_line_translations_shown].product(%w[de fr], %w[A B]).map { |name, language, label| "#{name}[#{language}][#{label}]" }.freeze
  PRODUCT_FORMS = [
    # 1, 14: "Prepare again"; "Run selected steps again" with its steps.
    [ "post", "/admin/products/:id/preparation/run", [], nil ],
    [ "post", "/admin/products/:id/preparation/run", %w[commit steps[]], nil ],
    # 2: "Retry failed steps".
    [ "post", "/admin/products/:id/preparation/run?retry=failed", [], nil ],
    # 3: "Finish review".
    [ "patch", "/admin/products/:id/preparation/review", %w[_method], nil ],
    # 4: "Prepare product".
    [ "post", "/admin/products/:id/preparation", [], nil ],
    # 5: the product's fields, "Save and prepare again".
    [
      "patch", "/admin/products/:id/preparation",
      %w[
        _method commit prepared[character] prepared[copy][features] prepared[copy][heading] prepared[copy][paragraph]
        prepared[dimensions][depth] prepared[dimensions][height] prepared[dimensions][width] prepared[edition_size] prepared[franchise_id]
        prepared[material] prepared[new_franchise] prepared[packed_size][depth] prepared[packed_size][height] prepared[packed_size][width]
        prepared[release_date] prepared[studio] prepared[theme] prepared[title]
        prepared[translations][de][features] prepared[translations][de][heading] prepared[translations][de][paragraph]
        prepared[translations][fr][features] prepared[translations][fr][heading] prepared[translations][fr][paragraph]
        prepared[warehouse_location]
      ],
      nil
    ],
    # 6: "unlock" a field; a placed image hands its place back the same way.
    [ "patch", "/admin/products/:id/preparation/unlock?field=character", %w[_method], nil ],
    [ "patch", "/admin/products/:id/preparation/unlock?field=first_image_sha256", %w[_method], nil ],
    # 7: "Read the shop's entries again".
    [ "post", "/admin/products/:id/preparation/references", [], nil ],
    # 8: a variant's "Save", with the shipping where a person enters it.
    [ "patch", "/admin/products/:id/preparation/variants/:variant_id", %w[_method commit variant[color] variant[edition] variant[name] variant[price_eur] variant[scale] variant[sku]], nil ],
    [
      "patch", "/admin/products/:id/preparation/variants/:variant_id",
      %w[_method commit variant[color] variant[edition] variant[manual_shipping_cost_eur] variant[name] variant[price_eur] variant[scale] variant[sku]], nil
    ],
    # 9: "unlock <name>" of a variant's field.
    [ "patch", "/admin/products/:id/preparation/unlock?field=price_eur&variant_id=:variant_id", %w[_method], nil ],
    # 10, 11, 12: "Take back", "Approve" with its question, "Leave out".
    [ "patch", "/admin/products/:id/preparation/images/:image_id?decision=undo", %w[_method], nil ],
    [ "patch", "/admin/products/:id/preparation/images/:image_id?decision=approve", %w[_method], "Approve this image for the shop? Look at it first." ],
    [ "patch", "/admin/products/:id/preparation/images/:image_id?decision=exclude", %w[_method], nil ],
    # 13: "First in shop", "Second (hover)".
    [ "patch", "/admin/products/:id/preparation/images/:image_id/place?place=first", %w[_method], nil ],
    [ "patch", "/admin/products/:id/preparation/images/:image_id/place?place=second", %w[_method], nil ],
    # 15, 16, 17: "Release"; "Mark for review" with its note; "Pause" and "Exclude from the import" with theirs.
    [ "patch", "/admin/products/:id/preparation/hold?state=release", %w[_method], nil ],
    [ "patch", "/admin/products/:id/preparation/review?state=flag", %w[_method commit note], nil ],
    [ "patch", "/admin/products/:id/preparation/hold", %w[_method note state state=exclude state=pause], nil ],
    # 18, 19, 20: the three dry runs.
    [ "post", "/admin/products/:id/shop/preview", [], nil ],
    [ "post", "/admin/products/:id/shop/preview?maintain=1", [], nil ],
    [ "post", "/admin/products/:id/shop/preview?activate=1", [], nil ],
    # 22: "Remove link".
    [ "delete", "/admin/products/:id/shop/link", %w[_method], "Remove the link? The next push would no longer complete this product of the shop." ],
    # 23, 24: "This is the product", "Another statue" of a product the reading found.
    [ "post", "/admin/products/:id/shop/link?shop_product=:shop_product", [], "Link this product to :shop_product? A push then completes that product and creates nothing." ],
    [
      "post", "/admin/products/:id/shop/other_statue?shop_product=:shop_product", [],
      "Is :shop_product another statue than this product? It then no longer stands in the way of creating this one."
    ],
    # 25: "Take back".
    [ "delete", "/admin/products/:id/shop/other_statue?shop_product=:shop_product", %w[_method], nil ],
    # 26: "Take the stock over", with the reading the person saw and the owner's own units per variant.
    [ "post", "/admin/products/:id/shop/take_over", %w[commit seen[:shop_variant] units[:shop_variant]], "Take the stock of these variants over? From then on the stock rule writes it." ],
    # 27, 28: "Record the purchase", "Void".
    [ "post", "/admin/products/:id/shop/purchases", %w[commit purchased_on quantity reference shop_variant], nil ],
    [ "delete", "/admin/products/:id/shop/purchases/:purchase_id", %w[_method], "Void this purchase? It is kept and no longer counts." ],
    # 29, 30: "Save the discount"; "End the discount" of one no run wrote, and of one a run wrote.
    [ "post", "/admin/products/:id/shop/discount", %w[amount commit ends_on shop_variant], nil ],
    [ "delete", "/admin/products/:id/shop/discount", %w[_method shop_variant], "End the discount? No run wrote it: the shop has nothing of it." ],
    [ "delete", "/admin/products/:id/shop/discount", %w[_method shop_variant], "End the discount? The next confirmed run of keeping the stock and prices puts the regular price back." ],
    # 31, 32, 33: "The same statue: join", "Another statue", "Undo" of a successor panel.
    [
      "post", "/admin/products/:id/preparation/successors/:candidate_id/join", [],
      "Join? The product of the shop reads the new listing from now on, with the same variants of the shop and the same ledger."
    ],
    [ "post", "/admin/products/:id/preparation/successors/:candidate_id/refusal", [], nil ],
    [
      "delete", "/admin/products/:id/preparation/successors/:candidate_id/join", %w[_method],
      "Undo the join? The product reads its former listing again and the new listing gets its own product back. What a maintenance run wrote stays."
    ],
    # 34: the page that confirms a write, "Write to <domain>" or "Activate in <domain>".
    [ "post", "/admin/products/:id/shop/push", %w[commit preview_id shop], nil ],
    # "Push & activate" (#97): the one form of the section "Shop", with the button that names the shop.
    [ "post", "/admin/products/:id/shop/push_and_activate", %w[basis_id digest shop], nil ],
    # 35 to 39: the supplier data's "Re-fetch details", "Re-run parser", "Retry image extraction", "Mark reviewed", "Flag for review".
    [ "post", "/admin/products/:id/refetch", [], nil ],
    [ "post", "/admin/products/:id/reparse", [], nil ],
    [ "post", "/admin/products/:id/retry_images", [], nil ],
    [ "patch", "/admin/products/:id/review", %w[_method], nil ],
    [ "patch", "/admin/products/:id/review?state=reopen", %w[_method], nil ],
    # 40, 41: new with #117, no row of the rebuild: "Save lines" of the panel "What the letters stand for", with a
    # field per letter the variants hold, and "Unlock" of a line a person wrote.
    # With each field goes what the page showed in it; and, once the letter of a person's line is on other variants, the mark "Still right".
    [ "patch", "/admin/products/:id/preparation/version_lines", %w[_method commit version_lines[A] version_lines[B] version_lines_shown[A] version_lines_shown[B]] + LINE_TRANSLATIONS, nil ],
    [
      "patch", "/admin/products/:id/preparation/version_lines",
      %w[_method commit version_lines[A] version_lines[B] version_lines_keep[] version_lines_shown[A] version_lines_shown[B]] + LINE_TRANSLATIONS, nil
    ],
    [ "patch", "/admin/products/:id/preparation/version_lines/unlock?label=A", %w[_method], nil ],
    # New with part 4 of #117, for a product the shop has: "Release these lines", "Take the release back", "Ask the photos".
    [ "patch", "/admin/products/:id/preparation/version_lines/release", %w[_method shown], nil ],
    [ "patch", "/admin/products/:id/preparation/version_lines/withdraw", %w[_method], nil ],
    [ "patch", "/admin/products/:id/preparation/version_lines/photos", %w[_method], nil ],
    # 43, new with #121: "Main or side" of this product alone, "Save". A form of its own beside the franchise; row 5 is as it was.
    [ "patch", "/admin/products/:id/preparation/standing", %w[_method commit standing], nil ],
    # 44, new with #51: "Give the stock back", the undo of a take-over.
    [ "post", "/admin/products/:id/shop/give_back", [], "Give the stock back to the shop? The stock rule no longer applies to this product." ],
    # 45, new with #51: "Pair", for a variant that lost its pair with the listing.
    [ "post", "/admin/products/:id/shop/pair_again", %w[commit listed shop_variant], "Pair these two variants? From then on the stock follows this variant of the listing." ],
    # 46, new with #51: "Release", for a pair that is wrong.
    [ "post", "/admin/products/:id/shop/release_pair", %w[shop_variant], "Release this pair? The app then no longer knows which variant of the listing it is, until you choose one." ],
    # 47, new with #170: "The same statue: join" for a product taken in for its stock, with which variant is which. Row 31 is as it was.
    [
      "post", "/admin/products/:id/preparation/successors/:candidate_id/join", %w[commit pairs[:variant_id]],
      "Join? The product of the shop follows the new listing from now on. Its stock stays the shop's until you take it over."
    ]
  ].freeze

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline
    sign_in_admin(admin)
  end

  def html = Nokogiri::HTML(response.body)

  # A product of the shop, as a question names it.
  SHOP_PRODUCT = %r{gid://shopify/Product/\d+}

  # Each form of the page's content as [method, path, control names, question].
  def forms_of(listing)
    page = html
    page.css("main form").map do |form|
      controls = form.css("input, select, textarea, button").to_a
      controls += page.css("[form='#{form['id']}']").to_a if form["id"].present?
      # The token of the request (off in tests) is no part of what a form sends on purpose.
      names = controls.filter_map { |control| control["name"].presence&.sub(/\A(seen|units)\[\d+\]\z/, '\1[:shop_variant]')&.sub(/\Apairs\[\d+\]\z/, "pairs[:variant_id]") } - %w[authenticity_token]
      named_buttons = controls.select { |control| control["name"].present? && control["name"] != "commit" && (control.name == "button" || control["type"] == "submit") }
      names += named_buttons.map { |button| "#{button['name']}=#{button['value']}" }
      method = form.at_css("input[name='_method']")&.[]("value") || form["method"]
      [ method.to_s.downcase, normalised(form["action"], listing), names.uniq.sort, form["data-turbo-confirm"]&.gsub(SHOP_PRODUCT, ":shop_product") ]
    end.uniq
  end

  def normalised(path, listing)
    path.to_s.sub("/admin/products/#{listing.id}/", "/admin/products/:id/").sub(%r{/admin/products/#{listing.id}\z}, "/admin/products/:id")
        .gsub(%r{/images/\d+}, "/images/:image_id").gsub(%r{/variants/\d+}, "/variants/:variant_id").gsub(/variant_id=\d+/, "variant_id=:variant_id")
        .gsub(/shop_product=[^&]+/, "shop_product=:shop_product").gsub(%r{/purchases/\d+}, "/purchases/:purchase_id").gsub(%r{/successors/\d+/}, "/successors/:candidate_id/")
  end

  # No form stands inside a form: the browser would drop the inner one.
  def nesting(body)
    depth = 0
    body.scan(%r{<form\b|</form>}).map { |tag| depth += (tag == "</form>" ? -1 : 1) }.max.to_i
  end

  def seen
    @seen ||= []
  end

  def look_at(path, listing)
    get path
    expect(response).to have_http_status(:ok)
    expect(nesting(response.body)).to be <= 1
    seen.concat(forms_of(listing))
  end

  # A product in review with a step that failed, a locked field and a locked
  # variant field, a variant whose shipping a person enters, images of every
  # status, and a place in the shop a person set.
  def in_review
    store_shop_values(editions: %w[Regular Deluxe])
    stub_openai_pipeline(
      "content_review" => openai_review(
        1 => "approved", 2 => "approved", 3 => [ "uncertain", "censored_genitals", "Hard to say." ],
        4 => [ "uncertain", "possible_minor", "Hard to say." ], 5 => [ "excluded", "exposed_genitals" ], 6 => [ "uncertain", "censored_genitals" ]
      )
    )
    listing = supplier_listing(
      **attributes, images: 6,
      variants: [
        { variant_key: "big", name: "Regular", options: { "Edition" => "Regular" }, full_price: BigDecimal("1395") },
        { variant_key: "small", name: "Deluxe", options: { "Edition" => "Deluxe" }, full_price: BigDecimal("609") }
      ]
    )
    prepared = prepare(listing).prepared
    decisions = Imports::Decisions.new(prepared, by: admin.email)
    images = prepared.images.order(:position).to_a
    decisions.decide_image(images[5], "approved")
    decisions.place_image(images[1], "first")
    decisions.correct("character" => "Messmer the Impaler")
    decisions.correct_variant(prepared.variants.find_by!(variant_key: "small"), "price_eur" => BigDecimal("999"))
    prepared.reload.steps.find_by!(name: "copy").update!(status: "failed", attempts: 3, error: { "class" => "Ai::Error", "message" => "boom" })
    expect(prepared.reload.state).to eq("review")
    stub_openai_pipeline
    listing
  end

  # A product whose variants hold the letters A and B, with a line a person wrote for A (rows 40, 41).
  def lettered
    store_shop_values(editions: %w[A B Regular Deluxe])
    listing = supplier_listing(
      **attributes, studio: "Letter Studio", external_id: "13", source_url: "https://www.fanaticanimestore.com/lettered/",
      variants: [ "A: Tokomaki", "B: Sufolaki" ].map { |value| { variant_key: value[0].downcase, name: value, options: { "Version" => value }, full_price: BigDecimal("609") } }
    )
    prepared = prepare(listing).prepared
    expect(prepared.variants.map(&:edition)).to eq(%w[A B])
    Imports::Decisions.new(prepared, by: admin.email).correct_version_lines("A" => "Tokomaki, the elder")
    listing
  end

  # --- the stand-in shop and the successor listings, as shop_spec.rb and successors_spec.rb build them ---

  # The shop configured and pushes from the admin interface released. Not nested: with_env clears its keys when it ends.
  def released(&block) = with_env(configured.merge("SHOPIFY_ADMIN_PUSH_ENABLED" => "true"), &block)
  def tab(listing) = admin_product_preparation_path(listing)
  def shop_path(listing, action) = "/admin/products/#{listing.id}/shop/#{action}"
  def confirmation_path(listing, preview) = "#{shop_path(listing, 'push')}?preview=#{preview.id}"
  def prepared_of(listing) = Imports::Intake.linked(listing)

  # A ready product of a studio of its own, so that no two products of an example share a SKU or a title.
  def ready(studio)
    listing = supplier_listing(**attributes, studio: studio, variants: [ { full_price: BigDecimal("609.00") } ])
    expect(prepare(listing).prepared.state).to eq("ready")
    listing
  end

  # The stand-in shop with these products, its references read. A new one takes the requests from then on. It lacks what
  # the import created in the one before, so that was not a moment ago (Shopify::ExistingProducts::RECENT).
  def shop_with(*products)
    ShopProduct.update_all(created_at: 2.hours.ago)
    shop = WritableShop.new(self, products: products)
    Shopify::ReferenceSync.call(client: shopify_client)
    shop
  end

  # A dry run read by its job: of a push, or with activate: "1" or maintain: "1" of its kind.
  def read_shop(listing, **kind)
    post shop_path(listing, "preview"), params: kind
    perform_enqueued_jobs(only: ShopPreviewJob)
    ShopPush.recent.first
  end

  # The write a person confirmed on the page of the dry run, done by its job.
  def confirm(listing, preview)
    post shop_path(listing, "push"), params: { preview_id: preview.id, shop: ShopifyHelpers::SHOP }
    perform_enqueued_jobs(only: ShopPushJob)
  end

  # A product of the shop with this product's title, found by a dry run: it stands in the way (rows 23, 24).
  def in_the_way
    listing = ready("Way Studio")
    shop_with(shop_product(title: prepared_of(listing).title))
    expect(read_shop(listing).problems).to include(a_hash_including("code" => "title_in_shop"))
    listing
  end

  # "Another statue" said of it (row 25). The product then waits for its next preparation.
  def said_to_be_another_statue(listing)
    post shop_path(listing, "other_statue"), params: { shop_product: ShopifyHelpers::SHOP_PRODUCT_ID }
    expect(prepared_of(listing).other_statues.size).to eq(1)
  end

  HAD_BEFORE = "gid://shopify/Product/7002".freeze

  # A product the shop had, linked by a person, whose stock a dry run read: not taken over yet (rows 22, 26).
  def had_by_the_shop
    listing = ready("Had Studio")
    prepared = prepared_of(listing)
    sku = prepared.variants.sole.sku
    shop_with(shop_product(id: HAD_BEFORE, variants: [ shop_variant("sku" => sku) ])).stock!(sku, 5)
    Imports::Decisions.new(prepared, by: admin.email).link_shop_product(HAD_BEFORE, basis: "title")
    read_shop(listing, maintain: "1")
    expect(prepared.shop_variants.sole).not_to be_managed
    listing
  end

  # Its stock taken over with one unit of the owner's, a purchase recorded and a discount no run wrote (rows 27 to 30).
  def taken_over(listing)
    variant = prepared_of(listing).shop_variants.sole
    post shop_path(listing, "take_over"), params: { units: { variant.id => "1" }, seen: { variant.id => variant.shop_read_at.utc.iso8601(6) } }
    post shop_path(listing, "purchases"), params: { shop_variant: variant.id, quantity: "2", purchased_on: FeedSettings.business_day.iso8601, reference: "PO-7" }
    post shop_path(listing, "discount"), params: { shop_variant: variant.id, amount: "50" }
    expect(variant.reload).to be_managed
    expect([ variant.purchases.count, variant.discounts.sole.written? ]).to eq([ 2, false ])
    variant
  end

  # A draft the import created, linked, complete: an activation dry run of it may be confirmed.
  def created_draft
    listing = ready("Draft Studio")
    shop = shop_with
    confirm(listing, read_shop(listing))
    shop.join_group(shop.product["id"], { "id" => "gid://shopify/SellingPlanGroup/77160218953", "name" => "Partial Payments" })
    expect(prepared_of(listing).shop_product).to be_created
    listing
  end

  def activation_dry_run(listing)
    preview = read_shop(listing, activate: "1")
    expect(preview).to have_attributes(dry_run: true, action: "activate", status: "planned")
    preview
  end

  # A discount of a product the import created, as a maintenance dry run would write it.
  def maintenance_dry_run_with_discount(listing)
    variant = prepared_of(listing).shop_variants.sole
    post shop_path(listing, "discount"), params: { shop_variant: variant.id, amount: "50" }
    preview = read_shop(listing, maintain: "1")
    expect(preview).to have_attributes(dry_run: true, action: "maintain", status: "planned")
    expect(preview.steps.map { |step| step["name"] }).to include("prices")
    preview
  end

  # An open proposal: the product of the shop whose pre-order closed, the new listing and the row.
  def proposal
    old = closed_preorder(supplier: supplier, files: %w[front back side top])
    fresh = new_listing(supplier: supplier, files: %w[front back other])
    candidate = SuccessorCandidate.create!(
      prepared_product: old, successor: fresh, product: fresh.supplier_product, former_product: old.supplier_product,
      evidence: Imports::Successors::Evidence.call(old, fresh).to_h, basis: Imports::Successors::Rule.predecessors(fresh).sole.basis, reasons: %w[switch_off]
    )
    [ old, fresh, candidate ]
  end

  it "posts what it posted: every form of the tabs Prepared data and Supplier data and of the page that confirms a write, in every state that shows it" do
    # A listing nobody prepared.
    fresh = supplier_listing(**attributes, studio: "Fresh Studio", external_id: "11", source_url: "https://www.fanaticanimestore.com/fresh/")
    look_at(admin_product_preparation_path(fresh), fresh)

    # In review.
    listing = in_review
    look_at(admin_product_preparation_path(listing), listing)

    # Held by a person.
    held = supplier_listing(**attributes, studio: "Held Studio", external_id: "12", source_url: "https://www.fanaticanimestore.com/held/")
    Imports::Decisions.new(prepare(held).prepared, by: admin.email).pause("Waiting.")
    look_at(admin_product_preparation_path(held), held)

    # Lettered variants, and a line a person wrote (rows 40, 41).
    with_letters = lettered
    look_at(admin_product_preparation_path(with_letters), with_letters)
    # The editions swapped since the person wrote the line of A: the form offers "Still right".
    PreparedProduct.joins(:sources).find_by!(prepared_product_sources: { product_id: with_letters.id }).variants.each { |variant| variant.update!(edition: variant.edition == "A" ? "B" : "A") }
    look_at(admin_product_preparation_path(with_letters), with_letters)

    # Lettered products the shop has: one whose lines may be released, and then taken back; one with an open letter.
    [ [ "A: Tokomaki", "B: Sufolaki" ], %w[A B] ].each_with_index do |values, index|
      in_shop = supplier_listing(
        **attributes, studio: "Shop Studio #{index}", external_id: "2#{index}", source_url: "https://www.fanaticanimestore.com/in-shop-#{index}/",
        variants: values.map { |value| { variant_key: value[0].downcase, name: value, options: { "Version" => value }, full_price: BigDecimal("609") } }
      )
      theirs = prepare(in_shop).prepared
      theirs.steps.find_by!(name: "version_lines").update!(result: {}, input_fingerprint: "a" * 64) if index == 1
      theirs.create_shop_product!(shopify_product_id: "gid://shopify/Product/66#{index}", origin: "existing", linked_by: admin.email)
      prepare(theirs.reload)
      with_env("IMPORT_AI_ENABLED" => "true", "OPENAI_API_KEY" => AiHelpers::TEST_API_KEY) { look_at(admin_product_preparation_path(in_shop), in_shop) }
      next if index == 1

      Imports::Decisions.new(theirs.reload, by: admin.email).release_version_lines(shown: Imports::VersionLineRelease.new(theirs).digest)
      look_at(admin_product_preparation_path(in_shop), in_shop)
    end

    released do
      # Row 34: the page that confirms a push that would create the product.
      lacking = ready("New Studio")
      shop_with
      look_at(confirmation_path(lacking, read_shop(lacking)), lacking)

      # Linked to a draft the import created, with an activation a person may confirm.
      linked = created_draft
      dry_run = activation_dry_run(linked)
      look_at(tab(linked), linked)
      # Row 21: the link to the page that confirms it, a GET.
      links = html.css("main a[href*='/shop/push']")
      expect(links.map { |link| [ link["href"], link.text.squish ] }.uniq).to eq([ [ "/admin/products/#{linked.id}/shop/push?preview=#{dry_run.id}", "Activate the draft…" ] ])
      expect(links.map { |link| link["data-turbo-method"] }.uniq).to eq([ nil ])
      # Row 34: the page that confirms the activation.
      look_at(confirmation_path(linked, dry_run), linked)

      # The same product with a discount: the page that confirms the maintenance run (row 34), and, once that
      # run wrote the discount, "End the discount" with its second question (row 30).
      maintenance = maintenance_dry_run_with_discount(linked)
      look_at(confirmation_path(linked, maintenance), linked)
      confirm(linked, maintenance)
      expect(Discount.sole).to be_written
      look_at(tab(linked), linked)

      # A product of the shop stands in the way (rows 23, 24); then it is said to be another statue (row 25).
      blocked = in_the_way
      look_at(tab(blocked), blocked)
      said_to_be_another_statue(blocked)
      look_at(tab(blocked), blocked)

      # A product the shop had, linked by a person (rows 22, 26); then taken over, with a purchase and a
      # discount no run wrote (rows 27, 28, 29 and 30 with its first question).
      had = had_by_the_shop
      look_at(tab(had), had)
      taken_over(had)
      look_at(tab(had), had)

      # A product taken in for its stock, one variant of which lost its pair with the listing (rows 45, 46).
      taken_in = stocked_product(skus: %w[lost-pair kept-pair])
      taken_in.update!(hold: "stock_only")
      PreparedVariantSource.where(prepared_variant: taken_in.variants.first).delete_all
      get tab(taken_in.supplier_product)
      # Of this page the new forms alone: "Remove link" asks another question on this hold, which this list never had.
      seen.concat(forms_of(taken_in.supplier_product).select { |_, path, _, _| path.end_with?("/pair_again", "/release_pair") })

      # A successor listing proposed, on the pages of both listings (rows 31, 32), and joined (row 33).
      old, successor, candidate = proposal
      look_at(tab(successor.supplier_product), successor.supplier_product)
      look_at(tab(old.supplier_product), old.supplier_product)
      Imports::Decisions.new(old, by: admin.email).join_successor(candidate)
      look_at(tab(candidate.product), candidate.product)

      # The same for a product taken in for its stock (row 47): of these pages the new form alone, as above.
      kept = taken_in_with_preorder(supplier: supplier, number: 9_170, variants: { "one" => { "Version" => "A" }, "two" => { "Version" => "B" } })
      returned = returned_in_stock(supplier: supplier)
      SuccessorCandidate.create!(prepared_product: kept, successor: returned, product: returned.supplier_product, former_product: kept.supplier_product)
      [ returned, kept ].each do |side|
        get tab(side.supplier_product)
        forms = forms_of(side.supplier_product).select { |_, path, _, _| path.include?("/successors/") }
        expect(forms.map { |_, path, _, _| path.split("/").last }).to eq(%w[join refusal])
        seen.concat(forms)
      end
    end

    # The supplier data of a listing that needs review, and of one that was reviewed.
    look_at(admin_product_path(fresh), fresh)
    fresh.update!(needs_review: false, reviewed_at: Time.current)
    look_at(admin_product_path(fresh), fresh)

    expect(seen.uniq).to match_array(PRODUCT_FORMS.map { |method, path, names, confirm| [ method, path, names.sort, confirm ] })
  end

  # The list above pins which forms exist; these pin which button sends which of them (#77, PR 4a review): a
  # button whose label and action were swapped would leave the list as it is.
  def buttons(scope)
    scope.css("button[type='submit'], button:not([type]), input[type='submit']").map do |button|
      form = button["form"].present? ? html.at_css("form##{button['form']}") : button.ancestors("form").first
      method = form.at_css("input[name='_method']")&.[]("value") || form["method"]
      label = button.name == "input" ? button["value"] : button.text.squish
      value = ("#{button['name']}=#{button['value']}" if button["name"].present? && button["name"] != "commit")
      [ label, method.to_s.downcase, form["action"], value ]
    end
  end

  it "sends from each decision and each image's button what its label says" do
    listing = in_review
    get admin_product_preparation_path(listing)
    base = "/admin/products/#{listing.id}/preparation"

    expect(buttons(html.at_css("details.menu"))).to eq([
      [ "Prepare again", "post", "#{base}/run", nil ], [ "Retry failed steps", "post", "#{base}/run?retry=failed", nil ],
      [ "Finish review", "patch", "#{base}/review", nil ], [ "Mark for review", "patch", "#{base}/review?state=flag", nil ],
      [ "Pause", "patch", "#{base}/hold", "state=pause" ], [ "Exclude from the import", "patch", "#{base}/hold", "state=exclude" ]
    ])

    actions = { "Take back" => "?decision=undo", "Approve" => "?decision=approve", "Leave out" => "?decision=exclude",
                "First in shop" => "/place?place=first", "Second (hover)" => "/place?place=second" }
    seen = html.css("#images li[id^='image-panel-']").flat_map do |panel|
      image = panel["id"].delete_prefix("image-panel-")
      buttons(panel).reject { |label, *| label == "Hand back" }.map do |label, method, action, value|
        expect([ method, action, value ]).to eq([ "patch", "#{base}/images/#{image}#{actions.fetch(label)}", nil ]), "#{label} of image #{image}"
        label
      end
    end
    expect(seen.uniq).to match_array(actions.keys)
    expect(html.css("#images form[data-turbo-confirm]").map { |form| form.at_css("button").text.squish }.uniq).to eq([ "Approve" ])

    held = supplier_listing(**attributes, studio: "Held Studio", external_id: "12", source_url: "https://www.fanaticanimestore.com/held/")
    Imports::Decisions.new(prepare(held).prepared, by: admin.email).exclude("Not ours.")
    get admin_product_preparation_path(held)
    expect(buttons(html.at_css("details.menu"))).to eq([ [ "Release", "patch", "/admin/products/#{held.id}/preparation/hold?state=release", nil ] ])
  end

  # The buttons a part of the page holds, without those of a part inside it: the section "Shop" without the
  # stock, the stock without the discounts. In any order: where a part stands is the rebuild's.
  def buttons_in(scope, without: nil)
    inner = without && html.at_css(without)
    buttons(html.at_css(scope)) - (inner ? buttons(inner) : [])
  end

  it "sends from each button of the section Shop, the stock, the discounts and a successor panel what its label says" do
    released do
      id = CGI.escape(ShopifyHelpers::SHOP_PRODUCT_ID)

      # A product of the shop in the way: the two decisions about it, and the dry run.
      blocked = in_the_way
      get tab(blocked)
      expect(html.at_css("#stock")).to be_nil
      expect(buttons_in("#shop")).to contain_exactly(
        [ "This is the product", "post", "#{shop_path(blocked, 'link')}?shop_product=#{id}", nil ],
        [ "Another statue", "post", "#{shop_path(blocked, 'other_statue')}?shop_product=#{id}", nil ],
        [ "Read the shop (dry run)", "post", shop_path(blocked, "preview"), nil ]
      )
      said_to_be_another_statue(blocked)
      get tab(blocked)
      expect(buttons_in("#shop")).to contain_exactly(
        [ "Take back", "delete", "#{shop_path(blocked, 'other_statue')}?shop_product=#{id}", nil ],
        [ "Read the shop (dry run)", "post", shop_path(blocked, "preview"), nil ]
      )

      # A product the shop had: the link, the two dry runs, the take-over and a discount.
      had = had_by_the_shop
      own = [
        [ "Remove link", "delete", shop_path(had, "link"), nil ], [ "Read the shop (dry run)", "post", shop_path(had, "preview"), nil ],
        [ "Check stock and prices (dry run)", "post", "#{shop_path(had, 'preview')}?maintain=1", nil ]
      ]
      get tab(had)
      expect(buttons_in("#shop", without: "#stock")).to match_array(own)
      expect(buttons_in("#stock", without: "#discounts")).to eq([ [ "Take the stock over", "post", shop_path(had, "take_over"), nil ] ])
      expect(buttons_in("#discounts")).to eq([ [ "Save the discount", "post", shop_path(had, "discount"), nil ] ])

      # Taken over: the purchases and the discount.
      variant = taken_over(had)
      get tab(had)
      expect(buttons_in("#shop", without: "#stock")).to match_array(own)
      expect(buttons_in("#stock", without: "#discounts")).to match_array(
        variant.purchases.map { |purchase| [ "Void", "delete", "#{shop_path(had, 'purchases')}/#{purchase.id}", nil ] } +
        [ [ "Record the purchase", "post", shop_path(had, "purchases"), nil ], [ "Give the stock back", "post", shop_path(had, "give_back"), nil ] ]
      )
      expect(buttons_in("#discounts")).to contain_exactly(
        [ "Save the discount", "post", shop_path(had, "discount"), nil ], [ "End the discount", "delete", shop_path(had, "discount"), nil ]
      )

      # A draft the import created: the third dry run, and no "Remove link".
      # "Activate" (#97) is offered once a reading found Seal's plan assigned, which the stand-in does by hand.
      draft = created_draft
      read_shop(draft)
      get tab(draft)
      expect(buttons_in("#shop", without: "#stock")).to contain_exactly(
        [ "Read the shop (dry run)", "post", shop_path(draft, "preview"), nil ],
        [ "Check stock and prices (dry run)", "post", "#{shop_path(draft, 'preview')}?maintain=1", nil ],
        [ "Check the draft for activation (dry run)", "post", "#{shop_path(draft, 'preview')}?activate=1", nil ],
        [ "Activate in #{ShopifyHelpers::SHOP}", "post", shop_path(draft, "push_and_activate"), nil ]
      )

      # A successor panel, on the pages of both listings and after the join.
      old, successor, candidate = proposal
      [ successor.supplier_product, old.supplier_product ].each do |listing|
        get tab(listing)
        base = "/admin/products/#{listing.id}/preparation/successors/#{candidate.id}"
        expect(buttons_in("#successor-#{candidate.id}")).to eq([ [ "The same statue: join", "post", "#{base}/join", nil ], [ "Another statue", "post", "#{base}/refusal", nil ] ])
      end
      Imports::Decisions.new(old, by: admin.email).join_successor(candidate)
      get tab(candidate.product)
      expect(buttons_in("#successor-#{candidate.id}")).to eq([ [ "Undo", "delete", "/admin/products/#{candidate.product_id}/preparation/successors/#{candidate.id}/join", nil ] ])
    end
  end

  it "disables the image buttons, the fields of both groups and the runs while a run is queued, and enables them otherwise" do
    listing = in_review
    image_buttons = -> { html.css("#images li[id^='image-panel-'] form button, #images [data-stray-place] form button") }
    groups = -> { %w[prepared[title] prepared[copy][heading]].map { |name| html.at_css("[name='#{name}']").ancestors("fieldset").first } }
    runs = -> { html.css("details.menu form[action$='/run'] button, details.menu form[action*='/run?'] button, details.menu form[action$='/review'] button") }

    get admin_product_preparation_path(listing)
    expect(image_buttons.call.size).to be >= 5
    expect(image_buttons.call.map { |button| button.key?("disabled") }.uniq).to eq([ false ])
    expect(groups.call.map { |fieldset| fieldset.key?("disabled") }).to eq([ false, false ])
    expect(runs.call.map { |button| button.key?("disabled") }).to eq([ false, false, false ])

    post run_admin_product_preparation_path(listing)
    get admin_product_preparation_path(listing)
    expect(image_buttons.call.map { |button| button.key?("disabled") }.uniq).to eq([ true ])
    expect(groups.call.map { |fieldset| fieldset.key?("disabled") }).to eq([ true, true ])
    expect(runs.call.map { |button| button.key?("disabled") }).to eq([ true, true, true ])
  end

  # { label => whether its buttons are disabled } of a part of the page; a label whose buttons differ fails.
  def disabled_in(scope)
    html.css("#{scope} button[type='submit'], #{scope} button:not([type]), #{scope} input[type='submit']")
        .group_by { |button| button.name == "input" ? button["value"] : button.text.squish }
        .transform_values { |same| same.map { |button| button.key?("disabled") }.uniq.sole }
  end

  # The page of a product before and while a dry run it asked for waits for its job.
  def while_the_shop_is_read(listing, scope)
    get tab(listing)
    before = disabled_in(scope)
    post shop_path(listing, "preview")
    get tab(listing)
    during = disabled_in(scope)
    perform_enqueued_jobs(only: ShopPreviewJob)
    [ before, during ]
  end

  it "disables the buttons of the section Shop while the shop is read, but for the take-over, and never those of a successor panel" do
    released do
      blocked = in_the_way
      before, during = while_the_shop_is_read(blocked, "#shop")
      expect(before).to eq("This is the product" => false, "Another statue" => false, "Read the shop (dry run)" => false)
      expect(during).to eq("This is the product" => true, "Another statue" => true, "Read the shop (dry run)" => true)

      said_to_be_another_statue(blocked)
      before, during = while_the_shop_is_read(blocked, "#shop")
      expect(before).to eq("Take back" => false, "Read the shop (dry run)" => false)
      expect(during).to eq("Take back" => true, "Read the shop (dry run)" => true)

      # "Take the stock over" is written as main writes it: not disabled, also while the shop is read (the
      # decision refuses under the product's lock all the same).
      had = had_by_the_shop
      before, during = while_the_shop_is_read(had, "#shop")
      labels = [ "Remove link", "Read the shop (dry run)", "Check stock and prices (dry run)", "Save the discount" ]
      expect(before).to eq(labels.index_with(false).merge("Take the stock over" => false))
      expect(during).to eq(labels.index_with(true).merge("Take the stock over" => false))

      read_shop(had, maintain: "1")
      taken_over(had)
      before, during = while_the_shop_is_read(had, "#shop")
      labels += [ "Void", "Record the purchase", "Give the stock back", "End the discount" ]
      expect(before).to eq(labels.index_with(false))
      expect(during).to eq(labels.index_with(true))

      draft = created_draft
      read_shop(draft)
      before, during = while_the_shop_is_read(draft, "#shop")
      labels = [ "Read the shop (dry run)", "Check stock and prices (dry run)", "Check the draft for activation (dry run)", "Record the purchase", "Save the discount" ]
      # "Push & activate" (#97) is not on the page while the shop is read: its form is written only where it is offered.
      expect(before).to eq(labels.index_with(false).merge("Activate in #{ShopifyHelpers::SHOP}" => false))
      expect(during).to eq(labels.index_with(true))

      # The buttons of a successor panel are never disabled, on either page nor after the join.
      old, successor, candidate = proposal
      panel = "#successor-#{candidate.id}"
      [ successor.supplier_product, old.supplier_product ].each do |listing|
        before, during = while_the_shop_is_read(listing, panel)
        expect([ before, during ]).to eq([ { "The same statue: join" => false, "Another statue" => false } ] * 2)
      end
      Imports::Decisions.new(old, by: admin.email).join_successor(candidate)
      before, during = while_the_shop_is_read(candidate.product, panel)
      expect([ before, during ]).to eq([ { "Undo" => false } ] * 2)
    end
  end

  it "links to the page that confirms a push from a dry run of a product the shop lacks, and nowhere else posts it" do
    with_env(configured.merge("SHOPIFY_ADMIN_PUSH_ENABLED" => "true", "SEAL_API_TOKEN" => SealHelpers::SEAL_TOKEN)) do
      listing = supplier_listing(**attributes, variants: [ { full_price: BigDecimal("609.00") } ])
      prepare(listing)
      shop = WritableShop.new(self, products: [])
      seal_with(shop: shop)
      Shopify::ReferenceSync.call(client: shopify_client)
      post "/admin/products/#{listing.id}/shop/preview"
      perform_enqueued_jobs(only: ShopPreviewJob)

      get admin_product_preparation_path(listing)

      links = html.css("main a[href*='/shop/push']")
      expect(links.map { |link| [ link["href"], link.text.squish ] }.uniq).to eq([ [ "/admin/products/#{listing.id}/shop/push?preview=#{ShopPush.sole.id}", "Push into the shop…" ] ])
      # The page posts no push: the write step by step stays behind its page. The one form that writes is "Push & activate" (#97).
      expect(html.css("main form[action$='/shop/push']")).to be_empty
      expect(html.css("main form[action*='/shop/push']").map { |form| form["action"] }).to eq([ "/admin/products/#{listing.id}/shop/push_and_activate" ])
      expect(nesting(response.body)).to be <= 1
    end
  end

  # The page that confirms a write (owner, 2026-12-09: the button of the page that names the product and the
  # shop is the confirmation; nothing is typed, and there is no dialog). It shows, and writes nothing.
  def expect_confirmation_page(listing, preview, heading:, button:)
    expect { get confirmation_path(listing, preview) }.not_to(change { [ ShopPushRequest.count, ShopPush.count, enqueued_jobs.size ] })
    expect(response).to have_http_status(:ok)
    main = html.at_css("main")
    expect(html.css("h1").map { |title| title.text.squish }).to eq([ heading ])

    form = main.css("form").sole
    expect([ form["method"], form["action"] ]).to eq([ "post", shop_path(listing, "push") ])
    controls = form.css("input, select, textarea, button")
    expect(controls.map { |control| [ control.name, control["type"], control["name"], control["value"] ] }).to eq(
      [ [ "input", "hidden", "preview_id", preview.id.to_s ], [ "input", "hidden", "shop", ShopifyHelpers::SHOP ], [ "input", "submit", "commit", button ] ]
    )
    expect(controls.last["class"].split).to include("btn", "btn-danger")
    expect(controls.last["class"].split).not_to include("btn-primary")
    expect(controls.last.key?("disabled")).to be(false)
    # No question before it, no dialog, and nothing else to press or fill in in its card.
    expect(main.css("[data-turbo-confirm], dialog")).to be_empty
    expect(form.ancestors("section").first.css("input, select, textarea, button, a").to_a).to eq(controls.to_a)
    expect(main.css("[role='alert']")).to be_empty
  end

  it "confirms a push, an activation and a maintenance run each on a page with one form that carries the dry run and the shop's domain, and one red button that names the domain" do
    listing = maintenance = nil
    released do
      lacking = ready("New Studio")
      shop_with
      expect_confirmation_page(lacking, read_shop(lacking), heading: "Push into the shop", button: "Write to #{ShopifyHelpers::SHOP}")

      listing = created_draft
      expect_confirmation_page(listing, activation_dry_run(listing), heading: "Activate the draft", button: "Activate in #{ShopifyHelpers::SHOP}")

      maintenance = maintenance_dry_run_with_discount(listing)
      expect_confirmation_page(listing, maintenance, heading: "Write the stock and prices", button: "Write to #{ShopifyHelpers::SHOP}")
    end

    # Without the release nothing can be confirmed: no form, and the page's first alert says why.
    with_env(configured) do
      get confirmation_path(listing, maintenance)

      expect(response).to have_http_status(:ok)
      expect(html.css("h1").map { |title| title.text.squish }).to eq([ "Write the stock and prices" ])
      expect(html.css("main form")).to be_empty
      expect(html.at_css("[role='alert']").text.squish).to eq("Nothing can be written from this dry run. #{Admin::ShopController::NOT_RELEASED}")
    end
  end

  # --- What a form carries beyond the names of its controls (review of PR 4b): the value of a hidden field,
  # the options of a list and what a field requires of what is typed, as main's views wrote them. ---

  PAIR_BEFORE = "gid://shopify/Product/7102".freeze

  # A product the shop had with two variants, both paired by their SKUs, and the stock of both taken over.
  def two_variants_taken_over
    store_shop_values(editions: %w[Regular Naughty])
    listing = supplier_listing(
      **attributes, studio: "Pair Studio",
      variants: [
        { variant_key: "regular", name: "Regular", options: { "Edition" => "Regular" }, full_price: BigDecimal("609.00") },
        { variant_key: "naughty", name: "Naughty", options: { "Edition" => "Naughty" }, full_price: BigDecimal("709.00") }
      ]
    )
    prepared = prepare(listing).prepared
    expect(prepared.state).to eq("ready")
    skus = prepared.variants.order(:id).map(&:sku)
    expect(skus.uniq.size).to eq(2)
    in_shop = skus.each_with_index.map do |sku, index|
      shop_variant("id" => "gid://shopify/ProductVariant/74#{index}1", "sku" => sku, "inventoryItem" => { "id" => "gid://shopify/InventoryItem/75#{index}1", "tracked" => true, "unitCost" => { "amount" => "322.52" } })
    end
    shop = shop_with(shop_product(id: PAIR_BEFORE, variants: in_shop))
    skus.each { |sku| shop.stock!(sku, 5) }
    Imports::Decisions.new(prepared, by: admin.email).link_shop_product(PAIR_BEFORE, basis: "title")
    read_shop(listing, maintain: "1")
    [ listing, prepared.shop_variants.order(:id).to_a ]
  end

  # What a field requires, as its attributes say it. An attribute a field lacks is nil.
  def requirements(field) = field.attributes.slice("required", "pattern", "inputmode", "min", "max", "step", "maxlength").transform_values(&:value)

  # #107: StoreMate's export in use proposes a number. The form is the one it was: a value is added, no field.
  it "is the same take-over form with StoreMate's export in use, with the proposal as the value" do
    released do
      listing, variants = two_variants_taken_over
      get tab(listing)
      form = -> { html.css("#stock form").find { |candidate| candidate["action"] == shop_path(listing, "take_over") } }
      controls = -> { form.call.css("input").map { |field| [ field["type"], field["name"], field["id"], (field["value"] if field["type"] == "hidden" && field["name"] != "authenticity_token"), requirements(field) ] } }
      before = controls.call
      expect(form.call.css("input[type='number']").map { |field| field["value"] }).to eq([ nil, nil ])

      decide_warehouses
      Stock::Storemate::Intake.new(by: admin.email).call(purchases: storemate_file(storemate_csv([ storemate_row_for(variants.first, 1, units: storemate_units(free: 3, linked: 1)) ]))).use!(by: admin.email)
      get tab(listing)

      expect(controls.call).to eq(before)
      expect(form.call.css("input[type='number']").map { |field| field["value"] }).to eq([ "3", nil ])
    end
  end

  it "carries in each discount's forms the variant of its own row, and offers in the purchase's list the managed variants by their ids" do
    released do
      listing, variants = two_variants_taken_over
      expect(variants.size).to eq(2)

      # Before the take-over: a field per variant, each named by its own variant, with the time of its own reading.
      get tab(listing)
      take_over = html.css("#stock form").find { |form| form["action"] == shop_path(listing, "take_over") }
      expect(take_over.css("input[type='hidden']").to_h { |field| [ field["name"], field["value"] ] }.except("authenticity_token")).to eq(
        variants.to_h { |variant| [ "seen[#{variant.id}]", variant.shop_read_at.utc.iso8601(6) ] }
      )
      expect(take_over.css("input[type='number']").map { |field| [ field["name"], field["id"], requirements(field) ] }).to eq(
        variants.map { |variant| [ "units[#{variant.id}]", "units_#{variant.id}", { "required" => "required", "min" => "0", "step" => "1" } ] }
      )
      expect(take_over.css("label").map { |label| label["for"] }).to eq(variants.map { |variant| "units_#{variant.id}" })

      post shop_path(listing, "take_over"), params: {
        units: variants.to_h { |variant| [ variant.id, "1" ] }, seen: variants.to_h { |variant| [ variant.id, variant.shop_read_at.utc.iso8601(6) ] }
      }
      variants.each { |variant| expect(variant.reload).to be_managed }
      post shop_path(listing, "discount"), params: { shop_variant: variants.last.id, amount: "50" }

      get tab(listing)

      # The purchase: the managed variants, each option with its own id and its SKU.
      purchase = html.css("#stock form").find { |form| form["action"] == shop_path(listing, "purchases") }
      expect(purchase.css("select[name='shop_variant'] option").map { |option| [ option["value"], option.text ] }).to eq(variants.map { |variant| [ variant.id.to_s, variant.sku ] })
      expect(purchase.css("input:not([type='hidden']):not([type='submit'])").to_h { |field| [ field["name"], requirements(field) ] }).to eq(
        "quantity" => { "required" => "required", "min" => "1", "step" => "1" },
        "purchased_on" => { "required" => "required", "max" => FeedSettings.business_day.iso8601 },
        "reference" => { "maxlength" => "100" }
      )

      # The discounts: a row per variant, and every form of a row names that row's variant.
      rows = variants.map { |variant| html.at_css("##{ActionView::RecordIdentifier.dom_id(variant, :discount)}") }
      expect(rows).to all(be_present)
      rows.zip(variants).each do |row, variant|
        expect(row.at_css(".font-mono").text).to eq(variant.sku)
        expect(row.css("form").map { |form| form.at_css("input[name='shop_variant']")["value"] }.uniq).to eq([ variant.id.to_s ])
        save = row.css("form").find { |form| form.at_css("input[type='submit']")&.[]("value") == "Save the discount" }
        expect(requirements(save.at_css("input[name='amount']"))).to eq("required" => "required", "pattern" => "\\d{1,6}([.,]\\d{1,2})?", "inputmode" => "decimal")
        expect(requirements(save.at_css("input[name='ends_on']"))).to eq("min" => FeedSettings.business_day.iso8601)
      end
      expect(rows.map { |row| row.css("form").size }).to eq([ 1, 2 ])
      expect(rows.last.at_css("input[name='amount']")["value"]).to eq("50.00")
      expect(rows.first.at_css("input[name='amount']")["value"]).to be_nil
    end
  end
end
