require "rails_helper"

# The first and the second image of a new product in the shop on the
# "Prepared data" tab (#80; docs/IMPORT.md, "The image order"): the shop's
# order, its marks, the model's line per photo and a person's two buttons.
RSpec.describe "Admin image order", type: :request do
  def queue_adapter_for_test = ActiveJob::QueueAdapters::TestAdapter.new

  let(:supplier) { create(:fnc_supplier) }
  let(:admin) { create(:admin_user, password: AdminHelpers::ADMIN_PASSWORD) }
  let(:product) do
    supplier_listing(
      supplier: supplier, original_title: "Elden Ring Messmer the Impaler 1/6 Scale Statue", franchise: "Elden Ring", character: "Messmer the Impaler",
      studio: "Dragon Studio", scale: "1:6", images: 4
    )
  end
  # #1 a banner, #2 the whole statue at the edge, #3 centred, #4 a closer view of #3.
  let(:framing) do
    {
      1 => { "kind" => "graphic", "framing" => "none", "position" => "none", "fill" => "none", "view" => "none" },
      2 => { "position" => "left", "fill" => "small" }, 4 => { "framing" => "most", "closer_view_of" => 3 }
    }
  end

  before do
    seed_ai_prices
    store_rate
    create(:franchise, name: "Elden Ring")
    stub_openai_pipeline("image_framing" => ->(body) { openai_framing(body, framing) })
    sign_in_admin(admin)
  end

  def page = Nokogiri::HTML(response.body)
  def page_text = page.text.squish
  def alert_text = page.at_css("[role='alert']")&.text&.strip
  def notice_text = page.at_css("[role='status']")&.text&.strip
  def tab = admin_product_preparation_path(product)
  def tiles = page.css("#images ul > li")
  def numbers = tiles.map { |tile| tile.at_css("[data-number]").text }
  def images(prepared) = prepared.images.order(:position).to_a
  def place_forms = page.css("#images [data-place-buttons] form").map { |form| form["action"] }

  it "shows the approved images in the shop's order, the first two marked, with what the model said of each photo" do
    prepared = prepare(product).prepared

    get tab

    expect(numbers).to eq(%w[#3 #4 #1 #2])
    expect(tiles[0].at_css("[data-place='first']").text.squish).to eq("1st in shop (chosen from the photos)")
    expect(tiles[1].at_css("[data-place='second']").text.squish).to eq("On hover (chosen from the photos)")
    expect(tiles.drop(2).map { |tile| tile.at_css("[data-place]") }).to all(be_nil)
    expect(tiles.map { |tile| tile.at_css("[data-shot]")&.text }).to eq(
      [ "Photo: whole, centre, large, front", "Photo: most, centre, large, front, closer view of #3", "Photo: graphic", "Photo: whole, left, small, front" ]
    )
    expect(page.at_css("#image-order").text.squish).to eq("In the shop: first #3, on hover #4, the rest in the supplier's order. The push still sends the supplier's order (#80, part 2).")
    expect(place_forms.size).to eq(8)
    expect(place_forms).to include(place_image_admin_product_preparation_path(product, images(prepared)[1], place: "first"))
    expect(page_text).not_to include("shots")
  end

  it "says that the supplier's order stays, and why, where nothing was placed" do
    framing.merge!(2 => { "framing" => "detail", "detail" => "foot_leg" }, 3 => { "confidence" => "low" }, 4 => { "framing" => "detail", "detail" => "prop" })
    prepare(product)

    get tab

    expect(numbers).to eq(%w[#1 #2 #3 #4])
    expect(tiles[0].at_css("[data-place='first']").text.squish).to eq("1st in shop (the supplier's order)")
    expect(page.at_css("#image-order").text.squish).to start_with(
      "The supplier's order: No photo shows the whole statue, or most of it centred, for sure: the supplier's order stays."
    )
  end

  it "says that the shop keeps the supplier's order while the image order waits, and the product is ready" do
    prepared = prepare(product).prepared
    prepared.steps.find_by!(name: "image_order").update!(status: "blocked", blocked_reason: "ai_budget")
    Imports::State.refresh!(prepared)

    get tab

    expect(prepared.reload.state).to eq("ready")
    expect(page.at_css("[data-order-pending]").text.squish).to eq(
      "The image order waits: the AI budget is used up. Until then the supplier's order is used, and the product can be pushed all the same."
    )
  end

  it "sets a place, locks it, and queues a run that keeps it" do
    prepared = prepare(product).prepared
    second = images(prepared)[1]

    expect { patch place_image_admin_product_preparation_path(product, second, place: "first") }.to have_enqueued_job(ProductPreparationJob).with(prepared.id, force: [], by: admin.email)
    follow_redirect!

    expect(notice_text).to eq("Image 2: first in the shop, locked. Preparing again…")
    expect(prepared.reload).to have_attributes(first_image_sha256: second.sha256)
    expect(prepared).to be_locked("first_image_sha256")
    expect(page.css("#images li").first.at_css("[data-place='first']").text.squish).to eq("1st in shop (set by a person)")
    # The place a person set is locked at its image, with the way to hand it back (#77, PR 4: no card "Locked fields").
    expect(page.css("#images li").first.at_css(".origin-locked").text.squish).to eq("Person")
    expect(page.css("#images li").first.css("form[action*='unlock']").map { |form| [ form["action"], form.text.squish ] })
      .to eq([ [ unlock_admin_product_preparation_path(product, field: "first_image_sha256"), "Hand back" ] ])

    perform_enqueued_jobs(only: ProductPreparationJob)
    expect(prepared.reload.first_image_sha256).to eq(second.sha256)
  end

  it "refuses an image that is not approved, and offers it no button" do
    stub_openai_pipeline(
      "content_review" => ->(body) { openai_review(review_numbers(body).index_with { |number| number == 2 ? [ "uncertain", "censored_genitals" ] : "approved" }) },
      "image_framing" => ->(body) { openai_framing(body) }
    )
    prepared = prepare(product).prepared
    undecided = images(prepared)[1]

    get tab
    expect(place_forms.grep(%r{/images/#{undecided.id}/})).to be_empty

    expect { patch place_image_admin_product_preparation_path(product, undecided, place: "first") }.not_to have_enqueued_job(ProductPreparationJob)
    follow_redirect!
    expect(alert_text).to eq("Only an approved image can get a place.")
    expect(prepared.reload.first_image_sha256).not_to eq(undecided.sha256)
  end

  it "refuses a place that is not one, and an image of another product" do
    prepared = prepare(product).prepared
    other = create(:prepared_image)

    patch place_image_admin_product_preparation_path(product, images(prepared).first, place: "third")
    expect(response).to have_http_status(:unprocessable_content)
    patch place_image_admin_product_preparation_path(product, other, place: "first")
    expect(response).to have_http_status(:not_found)
  end

  it "offers no button for a product the shop has, and refuses the place" do
    prepared = prepare(product).prepared
    Imports::Decisions.new(prepared, by: admin.email).link_shop_product("gid://shopify/Product/9001")

    get tab

    expect(place_forms).to be_empty
    expect(page.at_css("#image-order").text.squish).to start_with("The shop has this product: its images keep the order they have there.")
    expect(page.at_css("#images [data-place]")).to be_nil

    patch place_image_admin_product_preparation_path(product, images(prepared)[1], place: "first")
    follow_redirect!
    expect(alert_text).to eq("The shop has this product already, so its images keep the order they have there.")
  end

  # A place a person set before the shop had the product (#77, PR 4): no image carries it, since the shop keeps its own
  # order, but its lock is handed back under the gallery, as the card "Locked fields" did (Decisions#unlock asks no shop).
  it "shows no place at an image of a product the shop has, and hands back a place a person set under the gallery" do
    prepared = prepare(product).prepared
    Imports::Decisions.new(prepared, by: admin.email).place_image(images(prepared)[2], "first")
    Imports::Decisions.new(prepared.reload, by: admin.email).place_image(images(prepared)[3], "second")
    Imports::Decisions.new(prepared.reload, by: admin.email).link_shop_product("gid://shopify/Product/9001")
    expect(%w[first_image_sha256 second_image_sha256].map { |field| prepared.reload.locked?(field) }).to eq([ true, true ])

    get tab

    expect(tiles.css("[data-place], .origin-locked, form[action*='unlock']")).to be_empty
    expect(place_forms).to be_empty
    stray = page.css("#images [data-stray-place]")
    expect(stray.map { |line| line.text.squish }).to eq([
      "Person First image in the shop: set by a person, before the shop had the product. Hand back",
      "Person Second image (hover): set by a person, before the shop had the product. Hand back"
    ])
    expect(page.css("#images form[action*='unlock']").map { |form| form["action"] }).to eq([
      unlock_admin_product_preparation_path(product, field: "first_image_sha256"), unlock_admin_product_preparation_path(product, field: "second_image_sha256")
    ])
    # Under the images and their strip, before the notes on approving and placing.
    expect(stray.last.next_element.matches?("details.disclosure")).to be(true)

    expect { patch unlock_admin_product_preparation_path(product, field: "first_image_sha256") }.to have_enqueued_job(ProductPreparationJob)
    expect(prepared.reload.locked?("first_image_sha256")).to be(false)
  end

  # Departure 5 of PR 4a: a place whose image no panel shows any more (here its file changed) is handed back under the gallery.
  it "hands back a place whose image no panel shows any more" do
    prepared = prepare(product).prepared
    Imports::Decisions.new(prepared, by: admin.email).place_image(images(prepared)[2], "first")
    images(prepared.reload)[2].update_columns(sha256: "f" * 64)

    get tab

    expect(tiles.css(".origin-locked")).to be_empty
    expect(page.css("#images [data-stray-place]").map { |line| line.text.squish }).to eq([ "Person First image in the shop: set by a person. Hand back" ])
    expect(page.css("#images form[action*='unlock']").map { |form| form["action"] }).to eq([ unlock_admin_product_preparation_path(product, field: "first_image_sha256") ])
  end

  it "frees the place of an image a person leaves out, and queues a run that chooses again" do
    prepared = prepare(product).prepared
    first = images(prepared)[2]

    expect { patch image_admin_product_preparation_path(product, first, decision: "exclude") }.to have_enqueued_job(ProductPreparationJob)
    follow_redirect!

    expect(notice_text).to eq("Image 3: excluded. Its place in the shop is chosen again…")
    expect(prepared.reload.first_image_sha256).to be_nil
  end

  it "queues nothing when an image without a place is left out" do
    prepared = prepare(product).prepared

    expect { patch image_admin_product_preparation_path(product, images(prepared)[0], decision: "exclude") }.not_to have_enqueued_job(ProductPreparationJob)
  end
end
