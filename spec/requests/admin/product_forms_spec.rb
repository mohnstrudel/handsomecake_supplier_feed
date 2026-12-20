require "rails_helper"

# Every form of a product's page posts what it posted (#77, PR 4): the
# redesign arranges the page, its forms are today's. The list below was
# written from the views of main before the product page was rebuilt (PR 4a,
# rows 1 to 21 and 35 to 39 of the plan's section 3). A form that is new,
# gone or changed fails it; a form shown twice (a main action beside the title
# and the same button in its section) is one entry.
#
# Do not change this list to make a rebuild pass: a red line here is a bug in
# the rebuild. The forms of the shop's links and statues, the stock, the
# purchases, the discounts and the successor panel (rows 22 to 34) are left
# out until their files are rebuilt (PR 4b adds them first).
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

  # The forms of rows 22 to 34, whose files PR 4a does not touch.
  LATER_FORMS = %r{/shop/(?:link|other_statue|take_over|purchases|discount)\b|/successors/}

  # Rows 1 to 21 and 35 to 39, as main's views wrote them: the method, the
  # path with its query, the names of the controls (inside the form and those
  # that name it with form=; a named button also with its value; the
  # request's token aside), and the question a person confirms. :id is the
  # listing, :image_id an image, :variant_id a variant.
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
    # 35 to 39: the supplier data's "Re-fetch details", "Re-run parser", "Retry image extraction", "Mark reviewed", "Flag for review".
    [ "post", "/admin/products/:id/refetch", [], nil ],
    [ "post", "/admin/products/:id/reparse", [], nil ],
    [ "post", "/admin/products/:id/retry_images", [], nil ],
    [ "patch", "/admin/products/:id/review", %w[_method], nil ],
    [ "patch", "/admin/products/:id/review?state=reopen", %w[_method], nil ]
  ].freeze

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline
    sign_in_admin(admin)
  end

  def html = Nokogiri::HTML(response.body)

  # Each form of the page's content as [method, path, control names, question].
  def forms_of(listing)
    page = html
    page.css("main form").map do |form|
      controls = form.css("input, select, textarea, button").to_a
      controls += page.css("[form='#{form['id']}']").to_a if form["id"].present?
      # The token of the request (off in tests) is no part of what a form sends on purpose.
      names = controls.filter_map { |control| control["name"].presence } - %w[authenticity_token]
      named_buttons = controls.select { |control| control["name"].present? && control["name"] != "commit" && (control.name == "button" || control["type"] == "submit") }
      names += named_buttons.map { |button| "#{button['name']}=#{button['value']}" }
      method = form.at_css("input[name='_method']")&.[]("value") || form["method"]
      [ method.to_s.downcase, normalised(form["action"], listing), names.uniq.sort, form["data-turbo-confirm"] ]
    end.reject { |_method, path, _names, _confirm| path.match?(LATER_FORMS) }.uniq
  end

  def normalised(path, listing)
    path.to_s.sub("/admin/products/#{listing.id}/", "/admin/products/:id/").sub(%r{/admin/products/#{listing.id}\z}, "/admin/products/:id")
        .gsub(%r{/images/\d+}, "/images/:image_id").gsub(%r{/variants/\d+}, "/variants/:variant_id").gsub(/variant_id=\d+/, "variant_id=:variant_id")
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

  # A draft the import created, linked, whose activation dry run a person may confirm.
  def draft_with_activation_dry_run
    with_env(configured.merge("SHOPIFY_ADMIN_PUSH_ENABLED" => "true")) do
      listing = supplier_listing(**attributes, studio: "Draft Studio", variants: [ { full_price: BigDecimal("609.00") } ])
      prepared = prepare(listing).prepared
      expect(prepared.state).to eq("ready")
      shop = WritableShop.new(self, products: [])
      Shopify::ReferenceSync.call(client: shopify_client)
      post "/admin/products/#{listing.id}/shop/preview"
      perform_enqueued_jobs(only: ShopPreviewJob)
      post "/admin/products/#{listing.id}/shop/push", params: { preview_id: ShopPush.recent.first.id, shop: ShopifyHelpers::SHOP }
      perform_enqueued_jobs(only: ShopPushJob)
      shop.join_group(shop.product["id"], { "id" => "gid://shopify/SellingPlanGroup/77160218953", "name" => "Partial Payments" })
      post "/admin/products/#{listing.id}/shop/preview", params: { activate: "1" }
      perform_enqueued_jobs(only: ShopPreviewJob)
      expect(ShopPush.recent.first).to have_attributes(dry_run: true, action: "activate", status: "planned")
      expect(prepared.reload.shop_product).to be_created
      [ listing, ShopPush.recent.first ]
    end
  end

  it "posts what it posted: every form of the tabs Prepared data and Supplier data, in every state that shows it" do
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

    # Linked to a draft the import created, with an activation a person may confirm.
    linked, dry_run = draft_with_activation_dry_run
    with_env(configured.merge("SHOPIFY_ADMIN_PUSH_ENABLED" => "true")) do
      look_at(admin_product_preparation_path(linked), linked)
      # Row 21: the link to the page that confirms it, a GET.
      links = html.css("main a[href*='/shop/push']")
      expect(links.map { |link| [ link["href"], link.text.squish ] }.uniq).to eq([ [ "/admin/products/#{linked.id}/shop/push?preview=#{dry_run.id}", "Activate the draft…" ] ])
      expect(links.map { |link| link["data-turbo-method"] }.uniq).to eq([ nil ])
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

  it "links to the page that confirms a push from a dry run of a product the shop lacks, and nowhere else posts it" do
    with_env(configured.merge("SHOPIFY_ADMIN_PUSH_ENABLED" => "true")) do
      listing = supplier_listing(**attributes, variants: [ { full_price: BigDecimal("609.00") } ])
      prepare(listing)
      WritableShop.new(self, products: [])
      Shopify::ReferenceSync.call(client: shopify_client)
      post "/admin/products/#{listing.id}/shop/preview"
      perform_enqueued_jobs(only: ShopPreviewJob)

      get admin_product_preparation_path(listing)

      links = html.css("main a[href*='/shop/push']")
      expect(links.map { |link| [ link["href"], link.text.squish ] }.uniq).to eq([ [ "/admin/products/#{listing.id}/shop/push?preview=#{ShopPush.sole.id}", "Push into the shop…" ] ])
      expect(html.css("main form[action*='/shop/push']")).to be_empty
      expect(nesting(response.body)).to be <= 1
    end
  end
end
