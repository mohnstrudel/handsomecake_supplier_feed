require "rails_helper"

# The list of the supplier catalog as its filters and its sort order leave
# it (#77, PR 3): the rows, the numbers on the tabs and the filters that are
# set come from one object.
RSpec.describe Admin::CatalogList do
  let(:now) { Time.utc(2026, 12, 18, 23, 30) }
  let(:fnc) { create(:fnc_supplier) }

  around { |example| travel_to(now) { example.run } }

  def list(params = {}) = described_class.new(params)
  def titles(params = {}) = list(params).scope.map(&:original_title)

  def listing(title, **attributes)
    create(:product, :published, supplier: fnc, original_title: title, first_seen_at: now - 2.days, **attributes)
  end

  # Five listings: complete with a known price, complete without images, delisted with an unknown price, pending, failed.
  def world
    @world ||= {
      alpha: listing("Alpha Messmer", studio: "Singularity", franchise: "Elden Ring", min_full_price: BigDecimal("609"), max_full_price: BigDecimal("689.5"),
                                      availability: "preorder", needs_review: true, first_seen_at: now - 3.days)
                .tap { |product| create(:product_variant, product: product, full_price: BigDecimal("609")) && create(:product_image, product: product) },
      bravo: listing("Bravo Naruto", studio: "Rocket", franchise: "Naruto", min_full_price: BigDecimal("129"), max_full_price: BigDecimal("129"),
                                     availability: "in_stock", first_seen_at: now - 1.day)
                .tap { |product| create(:product_variant, product: product, full_price: BigDecimal("129")) },
      charlie: listing("Charlie Bust", studio: "Old", franchise: "Bleach", availability: "discontinued", min_full_price: nil, max_full_price: nil, delisted_at: now - 1.day, first_seen_at: now - 10.days)
                .tap { |product| create(:product_variant, product: product, full_price: nil) && create(:product_image, product: product) },
      delta: create(:product, supplier: fnc, original_title: "Delta Pending", first_seen_at: now - 1.hour),
      echo: create(:product, :failed, supplier: fnc, original_title: "Echo Failed", first_seen_at: now - 2.hours, needs_review: true)
    }
  end

  it "leaves what each filter alone leaves" do
    world

    expect(titles).to eq([ "Delta Pending", "Echo Failed", "Bravo Naruto", "Alpha Messmer", "Charlie Bust" ])
    expect(titles("status" => "complete")).to eq([ "Bravo Naruto", "Alpha Messmer", "Charlie Bust" ])
    expect(titles("q" => "naruto")).to eq([ "Bravo Naruto" ])
    expect(titles("supplier" => "fnc").size).to eq(5)
    expect(titles("supplier" => "other")).to eq([])
    expect(titles("availability" => "in_stock")).to eq([ "Bravo Naruto" ])
    expect(titles("studio" => "ROCK")).to eq([ "Bravo Naruto" ])
    expect(titles("franchise" => "elden")).to eq([ "Alpha Messmer" ])
    expect(titles("days" => "7")).to eq([ "Delta Pending", "Echo Failed", "Bravo Naruto", "Alpha Messmer" ])
    expect(titles("flag" => "needs_review")).to eq([ "Echo Failed", "Alpha Messmer" ])
    expect(titles("flag" => "missing_images")).to eq([ "Bravo Naruto" ])
    expect(titles("flag" => "unknown_price")).to eq([ "Charlie Bust" ])
    expect(titles("flag" => "delisted")).to eq([ "Charlie Bust" ])
  end

  # #114: what the scheduled run leaves to a person can be found.
  it "lists the listings that were old at first sight, by the one rule, within the other filters" do
    seen = now - 2.days
    old = listing("Old", first_seen_at: seen, first_picture_at: seen - 7.days - 1.second)
    failed = create(:product, :failed, supplier: fnc, original_title: "Old and failed", first_seen_at: seen - 1.day, first_picture_at: seen - 1.year)
    listing("A week", first_seen_at: seen, first_picture_at: seen - 7.days)
    listing("Undated", first_seen_at: seen)

    expect(titles("flag" => "old_at_first_sight", "sort" => "first_seen")).to eq([ old, failed ].map(&:original_title))
    expect(titles("flag" => "old_at_first_sight", "status" => "failed")).to eq([ "Old and failed" ])
    expect(list("flag" => "old_at_first_sight").shop_counts).to eq("not_prepared" => 2)
  end

  it "combines two filters" do
    world

    expect(titles("status" => "complete", "flag" => "needs_review")).to eq([ "Alpha Messmer" ])
    expect(titles("q" => "a", "days" => "7", "availability" => "preorder")).to eq([ "Alpha Messmer" ])
  end

  it "sorts by every order in both directions, unknown values last in both" do
    world

    described_class::SORTS.each_key do |sort|
      %w[asc desc].each do |direction|
        expect(titles("sort" => sort, "direction" => direction).size).to eq(5), "#{sort} #{direction}"
      end
    end
    expect(titles("sort" => "price", "direction" => "asc").first(2)).to eq([ "Bravo Naruto", "Alpha Messmer" ])
    expect(titles("sort" => "price", "direction" => "desc").first(2)).to eq([ "Alpha Messmer", "Bravo Naruto" ])
    expect(titles("sort" => "price", "direction" => "asc").last(3)).to match_array(titles("sort" => "price", "direction" => "desc").last(3))
    expect(titles("sort" => "title", "direction" => "asc")).to eq([ "Alpha Messmer", "Bravo Naruto", "Charlie Bust", "Delta Pending", "Echo Failed" ])
    expect(titles("sort" => "images", "direction" => "desc").first(2)).to match_array([ "Alpha Messmer", "Charlie Bust" ])
    expect(list("sort" => "nonsense", "direction" => "sideways")).to have_attributes(sort: "first_picture", direction: "desc")
    expect(list("sort" => [ "title" ], "direction" => [ "asc" ])).to have_attributes(sort: "first_picture", direction: "desc")
  end

  # #114. The first picture's date where there is one, the first sight where there is none, and never later than that.
  it "puts a listing at its place in the supplier's time by default, ties in one fixed order" do
    old = listing("Old at first sight", first_seen_at: now - 1.hour, first_picture_at: now - 200.days)
    newest = listing("Newest", first_seen_at: now - 5.hours, first_picture_at: now - 6.hours)
    undated = listing("Undated", first_seen_at: now - 8.hours)
    replaced = listing("Pictures all replaced since", first_seen_at: now - 300.days, first_picture_at: now - 1.minute)
    tied = Array.new(3) { |index| listing("Tied #{index}", first_seen_at: now - 7.hours - index.minutes, first_picture_at: now - 9.hours) }

    expected = [ newest, undated, *tied.reverse, old, replaced ].map(&:id)
    expect(list.scope.map(&:id)).to eq(expected)
    expect((0..6).flat_map { |page| list.scope.offset(page).limit(1).map(&:id) }).to eq(expected)
    expect(list("direction" => "asc").scope.map(&:id)).to eq([ replaced, old, *tied.reverse, undated, newest ].map(&:id))
    expect(list("sort" => "first_seen").scope.map(&:id).first(2)).to eq([ old.id, newest.id ])
    expect(list("days" => "7").scope.map(&:id)).to eq(expected.first(5))
    expect(list("days" => "today").total).to eq(5).and eq(Admin::CatalogNumbers.new.new_today)
    expect(Admin::CatalogNumbers.new.new_week).to eq(list("days" => "7").total)
  end

  it "reads its default order and a period from the index" do
    fnc
    Product.insert_all(Array.new(3000) do |index|
      { supplier_id: fnc.id, external_id: (50_000 + index).to_s, source_url: "https://example.com/#{index}/", first_seen_at: now - index.hours, last_seen_at: now,
        first_picture_at: (now - index.hours - 1.minute if index.odd?), created_at: now, updated_at: now }
    end)
    Product.connection.execute("ANALYZE products")
    plan = ->(scope) { scope.explain.inspect }

    default = plan.call(list.scope.except(:includes).limit(25))
    expect(default).to include("index_products_on_supplier_time_and_id")
    expect(default).not_to include("Sort")
    expect(plan.call(Product.new_at_supplier_since(now.beginning_of_day))).to include("index_products_on_supplier_time_and_id")
  end

  # Owner, decision W; by the state in the shop since #171.
  it "counts on every tab what a click on it lists, under every other filter that is set" do
    world
    while_creating_drafts do
      a_listing_in_every_state
      [ {}, { "q" => "a" }, { "flag" => "needs_review" }, { "days" => "today" }, { "availability" => "unknown" }, { "shop" => "no", "studio" => "o" },
        { "status" => "complete", "supplier" => "fnc" }, { "status" => "failed", "shop" => "draft" } ].each do |params|
        filtered = list(params)

        expect(filtered.tabs.keys).to start_with(described_class::TABS)
        Admin::ShopStates::ALL.each do |state|
          expect(filtered.shop_counts.fetch(state, 0)).to eq(list(params.merge("shop" => state)).scope.to_a.size), "#{params} #{state}"
        end
        expect(filtered.total).to eq(list(params.except("shop")).scope.to_a.size), params.to_s
      end
    end
  end

  it "has a tab for what the shop no longer has only while there is such a listing, or where it is asked for" do
    world
    expect(list.tabs.keys).to eq(described_class::TABS)
    expect(list("shop" => "gone").tabs.keys).to eq(described_class::TABS + %w[gone])

    in_the_shop(:missing).supplier_product.update!(original_title: "Vanished")
    expect(list.tabs).to include("gone" => "No longer in the shop")
    expect(list("q" => "alpha").tabs.keys).to eq(described_class::TABS)
    expect(titles("shop" => "gone")).to eq([ "Vanished" ])
  end

  # Every listing is in the shop, no longer in it, or not in it: "yes", the tab, "no".
  it "leaves no listing out of yes, no longer in the shop, and no, and none in two of them" do
    while_creating_drafts { a_listing_in_every_state }
    parts = %w[yes gone no].map { |value| list("shop" => value).scope.map(&:id) }

    expect(parts.flatten).to match_array(Product.ids)
    expect(parts.map(&:size)).to eq([ 4, 1, 10 ])
  end

  # #158: of what is not in the shop, what goes on by itself and what waits for a person.
  it "lists the listings whose row says Planned or Ready, waits for you, and counts them on the tabs" do
    world
    planned = ready_unlinked("Planned", listing: world[:alpha])
    waits = ready_unlinked("Waits", listing: world[:bravo]).tap { |prepared| read_by_run(prepared, blocked: "sku_in_shop") }
    create(:prepared_product, supplier_product: world[:charlie], state: "review")

    while_creating_drafts do
      { "planned" => planned, "waits" => waits }.each do |value, prepared|
        filtered = list("shop" => value)

        expect(filtered.scope.to_a).to eq([ prepared.supplier_product ])
        expect(filtered.shop_counts).to eq("planned" => 1, "waits" => 1, "review" => 1, "not_prepared" => 2)
        # The tab shows it, so no chip does; the address keeps it.
        expect(filtered.active).to eq({})
        expect(filtered.query).to eq("shop" => value)
        expect(filtered.outlook.for(Admin::ShopLinks.for(world.values).values).select { |_id, found| found.kind == value }.keys).to eq([ prepared.id ])
        expect(list("shop" => value, "status" => "failed").scope).to be_empty
        expect(list("shop" => value, "status" => "complete").total).to eq(3)
      end
      expect(list("shop" => "no").scope.to_a.size).to eq(5)
    end
    # While the run creates nothing, no listing is planned.
    expect(titles("shop" => "planned")).to eq([])
    expect(titles("shop" => "waits")).to match_array([ "Alpha Messmer", "Bravo Naruto" ])
  end

  it "has words for every value of the filter by the shop" do
    expect(described_class::SHOP_WORDS.keys).to match_array(described_class::SHOP)
    # The tab says what the row says.
    helper = Class.new { include Admin::ShopLinksHelper }
    expect(described_class::SHOP_WORDS.slice(*Admin::ShopOutlook::KINDS)).to eq(described_class::SHOP_WORDS.keys.filter_map { |kind| [ kind, helper::OUTLOOK_WORDS[kind] ] if helper::OUTLOOK_WORDS.key?(kind) }.to_h)
  end

  # Owner, decision J: "New today" and the list's "today" are the UTC day, not the business day.
  it "takes today as the UTC day, the boundary of New today on the dashboard" do
    fnc
    before_midnight = create(:product, supplier: fnc, original_title: "Before", first_seen_at: Time.utc(2026, 12, 17, 23, 59, 59))
    at_midnight = create(:product, supplier: fnc, original_title: "At", first_seen_at: Time.utc(2026, 12, 18, 0, 0, 0))
    after_midnight = create(:product, supplier: fnc, original_title: "After", first_seen_at: Time.utc(2026, 12, 18, 0, 0, 1))
    # In Berlin it is 19 December already: the business day began at 23:00 UTC.
    create(:product, supplier: fnc, original_title: "Late", first_seen_at: Time.utc(2026, 12, 18, 23, 10))

    today = list("days" => "today")

    expect(today.scope.map(&:id)).to include(at_midnight.id, after_midnight.id)
    expect(today.scope.map(&:id)).not_to include(before_midnight.id)
    expect(today.total).to eq(Admin::CatalogNumbers.new(now: now).new_today).and eq(3)
  end

  it "takes an array, a hash, an unknown value and an empty text as absent" do
    world
    every = titles

    [ { "status" => [ "complete" ] }, { "availability" => "sometimes" }, { "flag" => { "x" => "y" } }, { "days" => "soon" }, { "days" => [ "7" ] },
      { "studio" => [ "rocket" ] }, { "q" => " " }, { "shop" => "maybe" }, { "shop" => [ "yes" ] }, { "shop" => [ "planned" ] }, { "shop" => "Waits" }, { "supplier" => [ "fnc" ] } ].each do |params|
      expect(titles(params)).to eq(every), params.to_s
      expect(list(params).active).to eq({})
    end
  end

  # days=99999999999999999999 asked PostgreSQL for a date before any it takes, and the page answered 500.
  it "takes a period of at most ten years, and words its chip in the singular for one day" do
    world
    every = titles

    expect(list("days" => "99999999999999999999").days).to eq("3650")
    expect(titles("days" => "99999999999999999999")).to eq(every)
    expect(list("days" => "3651").days).to eq("3650")
    expect(list("days" => "3650").days).to eq("3650")
    expect([ "1", "7", "90", "today", nil ].map { |days| list("days" => days).days_words }).to eq([ "Last day", "Last 7 days", "Last 90 days", "Today", nil ])
  end

  it "says which filters are set, in a fixed order, and what Shop import takes over" do
    filtered = list("shop" => "yes", "flag" => "delisted", "q" => "messmer", "status" => "complete", "days" => "7", "studio" => " rocket ", "sort" => "title")

    expect(filtered.active).to eq("q" => "messmer", "studio" => "rocket", "days" => "7", "flag" => "delisted", "status" => "complete", "shop" => "yes")
    expect(filtered.compatible).to eq("q" => "messmer", "shop" => "yes")
    Admin::ImportList::COMPATIBLE_SHOP.each { |value| expect(list("shop" => value).compatible).to eq("shop" => value) }
    # A state Shop import has no filter for is not handed over.
    expect(list("shop" => "draft", "q" => "messmer").compatible).to eq("q" => "messmer")
    # A state with a tab has no chip, a rarer one has.
    expect([ list("shop" => "draft").active, list("shop" => "gone").active, list("shop" => "archived").active ]).to eq([ {}, {}, { "shop" => "archived" } ])
    expect(list("shop" => "draft")).to be_filtered
    expect(list("sort" => "title")).not_to be_filtered
    expect(list("status" => "failed")).to be_filtered
  end

  it "gives the address of what it took, without a value it ignored, and the order only where it is not the default" do
    expect(list("q" => " messmer ", "status" => "failed", "flag" => "bogus", "sort" => "(SELECT 1)", "page" => "3", "host" => "evil.example").query)
      .to eq("q" => "messmer", "status" => "failed")
    expect(list("sort" => "title", "direction" => "desc").query).to eq("sort" => "title", "direction" => "desc")
    expect(list("sort" => "first_seen", "direction" => "asc").query).to eq("sort" => "first_seen", "direction" => "asc")
    expect(list("sort" => "first_seen", "direction" => "desc").query).to eq("sort" => "first_seen", "direction" => "desc")
    expect(list("sort" => "first_picture", "direction" => "desc", "days" => "7abc").query).to eq("days" => "7")
  end

  it "finds the listings of a page that would be listed as missing images or with an unknown full price, by the filters' scopes" do
    world
    page = list.scope.to_a
    attention = nil

    expect(count_queries { attention = list.attention(page.map(&:id)) }).to eq(2)
    expect(attention["missing_images"]).to eq(Product.without_images.pluck(:id).to_set)
    expect(attention["unknown_price"]).to eq(Product.with_unknown_full_price.pluck(:id).to_set)
    expect(attention["unknown_price"]).to eq(Set[world[:charlie].id])
    expect(count_queries { list.attention([]) }).to eq(0)
  end
end
