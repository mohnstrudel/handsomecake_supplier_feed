require "rails_helper"

# Whether a supplier's listing is in the shop, as the lists of the admin
# interface read it: from the database, a page at a time.
RSpec.describe Admin::ShopLinks do
  let(:now) { Time.utc(2026, 12, 10, 12, 0) }

  around { |example| travel_to(now) { example.run } }

  def listing = create(:product, :published)

  def prepare(product) = create(:prepared_product, supplier_product: product)

  def link(prepared, number, origin: "created")
    prepared.create_shop_product!(shopify_product_id: "gid://shopify/Product/#{number}", origin: origin, linked_by: "owner@example.com")
    prepared
  end

  def pushed(prepared, at:, status: nil, shop_id: prepared.shop_product.shopify_product_id)
    prepared.shop_pushes.create!(dry_run: true, status: "planned", started_by: "owner@example.com", shopify_product_id: shop_id, product_status: status, finished_at: at)
  end

  it "says for each listing whether the prepared product it belongs to is in the shop, with the status the section Shop shows" do
    not_prepared = listing
    not_linked = listing.tap { |product| prepare(product) }
    active = listing.tap do |product|
      record = link(prepare(product), 7001)
      pushed(record, at: now - 3.hours, status: "DRAFT")
      pushed(record, at: now - 2.hours, status: "ACTIVE")
      pushed(record, at: now - 1.hour)
    end
    unread = listing.tap { |product| link(prepare(product), 7002, origin: "existing") }
    # The latest reading was of the product the link named before.
    relinked = listing.tap { |product| pushed(link(prepare(product), 7003), at: now - 1.hour, status: "ACTIVE", shop_id: "gid://shopify/Product/7999") }

    entries = described_class.for([ not_prepared, not_linked, active, unread, relinked ])

    expect(entries.transform_values { |entry| [ entry.prepared?, entry.in_shop?, entry.created?, entry.status, entry.read_at ] }).to eq(
      not_prepared.id => [ false, false, false, nil, nil ],
      not_linked.id => [ true, false, false, nil, nil ],
      active.id => [ true, true, true, "ACTIVE", now - 2.hours ],
      unread.id => [ true, true, false, nil, nil ],
      relinked.id => [ true, true, true, nil, nil ]
    )
    [ not_linked, active, unread, relinked ].each do |product|
      shop = Shopify::Overview.new(Imports::Intake.linked(product))
      expect(entries[product.id]).to have_attributes(prepared_product_id: shop.prepared.id, shopify_product_id: shop.link&.shopify_product_id,
                                                     origin: shop.link&.origin, status: shop.product_status)
      expect(entries[product.id].read_at).to eq(shop.state.read_at) if shop.product_status
    end
  end

  # The catalog's grid shows the placeholder for such a listing (#77, PR 3), as Shop import does for the prepared row.
  it "says whether the import excluded the listing's prepared product, by its state or a person's hold" do
    excluded = listing.tap { |product| create(:prepared_product, supplier_product: product, state: "excluded") }
    ruled_out = listing.tap { |product| create(:prepared_product, supplier_product: product, state: "review", hold: "excluded") }
    joined = listing.tap { |product| create(:prepared_product, supplier_product: product, state: "excluded", hold: "joined") }
    paused = listing.tap { |product| create(:prepared_product, supplier_product: product, state: "ready", hold: "paused") }
    linked = listing.tap { |product| link(prepare(product), 7001) }
    not_prepared = listing

    entries = described_class.for([ excluded, ruled_out, joined, paused, linked, not_prepared ])

    expect(entries.transform_values(&:excluded?)).to eq(excluded.id => true, ruled_out.id => true, joined.id => true, paused.id => false,
                                                        linked.id => false, not_prepared.id => false)
    expect(entries.fetch(linked.id).in_shop?).to be(true)
    # The same, by prepared product.
    by_prepared = described_class.for_prepared([ excluded, paused, linked ].map { |product| Imports::Intake.linked(product).id })
    expect(by_prepared.values.map(&:excluded?)).to eq([ true, false, false ])
  end

  # What the lists say of a product that is not in the shop follows from these (#158; Admin::ShopOutlook).
  it "says where the listing's prepared product stands: its state, its hold and the first reason it is excluded for" do
    reasons = [ { "code" => "not_a_statue", "detail" => "…" }, { "code" => "supplier_delisted", "detail" => "…" } ]
    excluded = listing.tap { |product| create(:prepared_product, supplier_product: product, state: "excluded", exclusion_reasons: reasons) }
    paused = listing.tap { |product| create(:prepared_product, supplier_product: product, state: "ready", hold: "paused") }
    linked = listing.tap { |product| link(create(:prepared_product, supplier_product: product, state: "ready"), 7001) }
    not_prepared = listing

    by_listing = described_class.for([ excluded, paused, linked, not_prepared ])

    expect(by_listing.transform_values { |entry| [ entry.state, entry.hold, entry.exclusion ] }).to eq(
      excluded.id => [ "excluded", nil, "not_a_statue" ], paused.id => [ "ready", "paused", nil ], linked.id => [ "ready", nil, nil ], not_prepared.id => [ nil, nil, nil ]
    )
    expect(described_class.for_prepared([ Imports::Intake.linked(excluded).id ]).values).to eq([ by_listing.fetch(excluded.id) ])
  end

  it "counts every listing of a prepared product, also one it was listed under before" do
    record = prepare(listing)
    former = listing
    record.sources.create!(product: former, role: "alias", source_url: former.source_url)
    link(record, 7001)

    expect(described_class.for([ record.supplier_product, former ]).values.map(&:in_shop?)).to eq([ true, true ])
  end

  it "takes the prepared product a listing belongs to as Imports::Intake.linked does: the first" do
    product = listing
    first = prepare(product)
    second = link(create(:prepared_product), 7001)
    second.sources.create!(product: product, role: "primary", source_url: product.source_url)

    expect(Imports::Intake.linked(product)).to eq(first)
    expect(described_class.for([ product ])[product.id]).to have_attributes(prepared_product_id: first.id, in_shop?: false)

    link(first, 7002)

    expect(described_class.for([ product ])[product.id]).to have_attributes(prepared_product_id: first.id, shopify_product_id: "gid://shopify/Product/7002")
  end

  # #171: the shop had it, and the latest push that looked did not find it.
  it "says that a product is no longer in the shop, with the time, and rests one a person excluded since as excluded" do
    gone = in_the_shop(:missing, at: now - 3.hours)
    excluded = in_the_shop(:missing, state: "excluded")
    back = in_the_shop(:missing).tap { |prepared| looked(prepared, "DRAFT", at: now - 1.hour) }
    entries = described_class.for([ gone, excluded, back ].map(&:supplier_product)).values

    expect(entries.map { |entry| [ entry.linked?, entry.in_shop?, entry.gone?, entry.status ] }).to eq([ [ true, false, true, nil ], [ true, false, false, nil ], [ true, true, false, "DRAFT" ] ])
    expect(entries.first.read_at).to eq(now - 3.hours)
    expect(described_class.for_prepared([ gone, excluded, back ].map(&:id)).values).to eq(entries)

    listed = ->(filter) { described_class.prepared(PreparedProduct.all, filter).to_a }
    expect(%w[yes created gone no open].index_with(&listed)).to eq("yes" => [ back ], "created" => [ back ], "gone" => [ gone ], "no" => [ excluded ], "open" => [])
  end

  it "narrows prepared products to those in the shop, by how they got there, with something open, or not in the shop" do
    world = shop_in_every_state(now: now)
    narrowed = ->(filter) { described_class.prepared(PreparedProduct.all, filter) }

    expect(narrowed.call("yes")).to contain_exactly(*world.values_at(:reviewed, :created, :blocked_now, :refused, :excluded_linked, :relinked, :delisted_linked))
    expect(narrowed.call("created")).to contain_exactly(world[:created], world[:refused])
    expect(narrowed.call("existing")).to contain_exactly(*world.values_at(:reviewed, :blocked_now, :excluded_linked, :relinked, :delisted_linked))
    expect(narrowed.call("open")).to contain_exactly(world[:reviewed], world[:blocked_now], world[:refused])
    expect(narrowed.call("no")).to contain_exactly(*world.values_at(:fresh, :waiting, :failing, :ready_new, :ready_blocked, :excluded_alone))
    expect(described_class.prepared(PreparedProduct.in_state("ready"), "open")).to eq([ world[:blocked_now] ])
    expect { narrowed.call("maybe") }.to raise_error(ArgumentError)
  end

  # Shop import's column "Shop" (#77, PR 3): the same entries, by prepared product.
  describe "for the prepared products of a page" do
    it "says what #for says of the same products' listings" do
      world = shop_in_every_state(now: now)
      prepared = world.except(:unprepared, :gone).values

      by_prepared = described_class.for_prepared(prepared.map(&:id))
      by_listing = described_class.for(prepared.map(&:supplier_product))

      prepared.each { |record| expect(by_prepared.fetch(record.id)).to eq(by_listing.fetch(record.supplier_product.id)), record.import_key }
      expect(by_prepared.values.count(&:in_shop?)).to eq(7)
      expect(by_prepared.fetch(world[:relinked].id).status).to be_nil
      expect(by_prepared.fetch(world[:created].id)).to have_attributes(status: "ACTIVE", created?: true)
    end

    it "reads no status for a product that is not linked, whatever its pushes read" do
      unlinked = prepare(listing)
      unlinked.shop_pushes.create!(dry_run: true, status: "planned", started_by: "owner@example.com", shopify_product_id: nil, product_status: "ACTIVE", finished_at: now)

      expect(described_class.for_prepared([ unlinked.id ]).fetch(unlinked.id)).to have_attributes(in_shop?: false, status: nil, read_at: nil)
    end

    it "finds those whose latest push left something open, as the filter open lists them" do
      world = shop_in_every_state(now: now)
      ids = world.except(:unprepared, :gone).values.map(&:id)

      expect(described_class.open_among(ids)).to eq(described_class.prepared(PreparedProduct.all, "open").pluck(:id).to_set)
      expect(described_class.open_among(ids)).to eq(Set[world[:reviewed].id, world[:blocked_now].id, world[:refused].id])
      # Blocked, and not in the shop: nothing is open in the shop.
      expect(described_class.open_among(ids)).not_to include(world[:ready_blocked].id)
    end

    it "reads a page in two queries and one, whatever its length" do
      world = shop_in_every_state(now: now)
      short = world.values_at(:created, :fresh).map(&:id)
      long = world.except(:unprepared, :gone).values.map(&:id)

      expect(count_queries { described_class.for_prepared(short) }).to eq(2)
      expect(count_queries { described_class.for_prepared(long) }).to eq(2)
      expect(count_queries { described_class.open_among(long) }).to eq(1)
      expect(count_queries { expect(described_class.for_prepared([])).to eq({}) }).to eq(0)
      expect(count_queries { expect(described_class.open_among([])).to be_empty }).to eq(0)
    end
  end

  it "reads a page in two queries, whatever its length, and none for an empty one" do
    short = [ listing.tap { |product| pushed(link(prepare(product), 7001), at: now, status: "ACTIVE") } ]
    long = short + Array.new(4) { |n| listing.tap { |product| pushed(link(prepare(product), 7100 + n), at: now, status: "DRAFT") } }
    long += [ listing, listing.tap { |product| prepare(product) } ]
    alone = [ listing ]

    expect(count_queries { described_class.for(short) }).to eq(2)
    expect(count_queries { described_class.for(long) }).to eq(2)
    expect(count_queries { described_class.for(alone) }).to eq(1)
    expect(count_queries { expect(described_class.for([])).to eq({}) }).to eq(0)
  end
end
