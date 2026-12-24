require "rails_helper"

# What the page "Franchises" reads (#115 and its review), from the database
# alone: which entry of the shop a franchise has, which ones a person may
# say it is, and what its button carries of them.
RSpec.describe Admin::FranchiseList do
  include ShopifyHelpers

  before do
    read_shop_references
    WebMock.reset_executed_requests!
  end

  def shop_entry(id, name) = ShopReference.create!(kind: "entry", reference_type: "franchise", shop_id: "gid://shopify/Metaobject/#{id}", handle: name.parameterize, name: name,
                                                   name_key: Shopify::References.key(name), data: {}, read_at: Time.current)
  def row_of(franchise) = described_class.new.find(franchise)

  it "asks nothing of the shop and writes nothing" do
    create(:franchise, name: "Sakamoto Days", status: "proposed")
    before = [ Franchise, FranchiseAlias, ShopReference, FranchisePush ].map { |model| model.order(:id).map(&:attributes) }

    described_class.new.rows

    expect([ Franchise, FranchiseAlias, ShopReference, FranchisePush ].map { |model| model.order(:id).map(&:attributes) }).to eq(before)
    expect(WebMock::RequestRegistry.instance.requested_signatures.hash).to be_empty
  end

  it "counts the prepared products of each franchise, and 0 where there are none" do
    with_products = create(:franchise, name: "Sakamoto Days", status: "confirmed")
    without = create(:franchise, name: "Quiet Orchard", status: "confirmed")
    create_list(:prepared_product, 2, franchise: with_products)
    create(:prepared_product, franchise: nil)

    expect(row_of(with_products).products).to eq(2)
    expect(row_of(without).products).to eq(0)
  end

  # Main or side (#121): what the form preselects, and the order of the rows.
  describe "main or side" do
    def entry_of(name) = ShopReference.find_by!(kind: "entry", reference_type: "franchise", name: name)
    def counted(name, tally) = entry_of(name).update!(data: entry_of(name).data.merge("categories" => tally))
    def sorted(name, standing) = Franchises::Directory.new.set_standing(Franchise.find_by!(name: name), standing, by: "anna@example.com")

    it "counts the shop's products of a franchise from the tally of the latest reading, and knows none where the reading has no entry" do
      unknown = create(:franchise, name: "Sakamoto Days", status: "confirmed")

      expect(row_of(Franchise.find_by!(name: "Elden Ring")).shop_products).to eq(3)
      expect(row_of(Franchise.find_by!(name: "Deathnote")).shop_products).to eq(2)
      expect(row_of(unknown).shop_products).to be_nil
      entry_of("Re:Zero").update!(data: {})
      expect(row_of(Franchise.find_by!(name: "Re:Zero")).shop_products).to eq(0)
    end

    it "proposes main from five products of the shop on, side below and where nothing is known, and stores nothing of it" do
      counted("Elden Ring", "Computer Games" => 3, "Anime and Manga" => 2)
      counted("Deathnote", "Computer Games" => 4)
      unknown = create(:franchise, name: "Sakamoto Days", status: "confirmed")
      rows = [ "Elden Ring", "Deathnote" ].map { |name| row_of(Franchise.find_by!(name: name)) } << row_of(unknown)

      expect(rows.map { |row| [ row.shop_products, row.proposed_standing, row.standing, row.sorted? ] })
        .to eq([ [ 5, "main", "main", false ], [ 4, "side", "side", false ], [ nil, "side", "side", false ] ])
      expect(Franchise.where.not(standing: nil)).to be_empty
    end

    it "shows a person's word where there is one, whatever the shop's number would propose" do
      counted("Elden Ring", "Computer Games" => 40)
      sorted("Elden Ring", "side")
      sorted("Deathnote", "main")

      expect(row_of(Franchise.find_by!(name: "Elden Ring"))).to have_attributes(standing: "side", proposed_standing: "main", sorted?: true)
      expect(row_of(Franchise.find_by!(name: "Deathnote"))).to have_attributes(standing: "main", proposed_standing: "side", sorted?: true)
    end

    it "counts what is not sorted, and knows a main franchise only where a person said so" do
      expect(described_class.new).to have_attributes(unsorted: 3, any_main?: false)
      sorted("Elden Ring", "side")
      expect(described_class.new).to have_attributes(unsorted: 2, any_main?: false)
      sorted("Deathnote", "main")
      expect(described_class.new).to have_attributes(unsorted: 1, any_main?: true)
    end

    # The dashboard and the daily report ask for this number alone (Admin::ShopNumbers).
    it "counts what is not sorted the same whether the page's rows were read or not, and reads only those franchises for it" do
      sorted("Elden Ring", "side")
      sorted("Deathnote", "main")
      create(:franchise, name: "Sakamoto Days", status: "confirmed")
      # A proposal with "Confirm" is sorted by its own form: the table's form does not count it.
      confirm = create(:franchise, name: "Proposed Only", status: "proposed", origin: "model")
      expect(row_of(confirm)).to have_attributes(confirms?: true, to_sort?: false)

      with_rows = described_class.new.tap(&:rows)
      # The page has its rows: the number costs it nothing further.
      expect(count_queries { expect(with_rows.unsorted).to eq(2) }).to eq(0)
      expect(described_class.new.unsorted).to eq(2)
      expect(with_rows.rows.count(&:to_sort?)).to eq(2)

      loaded = []
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
        loaded << payload[:sql] if payload[:sql].match?(/FROM "franchises"/)
      end
      described_class.new.unsorted
      ActiveSupport::Notifications.unsubscribe(subscriber)
      expect(loaded.size).to eq(1)
      expect(loaded.first).to include(%("franchises"."standing" IS NULL))
    end

    # The slow part of a row: every franchise without an entry against every entry of the shop.
    it "counts them without a search for similar names, and the same where the shop has such names" do
      near = create(:franchise, name: "Elden Rings", status: "confirmed")
      confirm = create(:franchise, name: "Elden Ringe", status: "proposed", origin: "model")
      with_rows = described_class.new.tap(&:rows)
      expect([ near, confirm ].map { |franchise| with_rows.find(franchise).similar.map { |entry| entry["name"] } }).to all(include("Elden Ring"))
      number = with_rows.unsorted

      expect(Franchises::Similarity).not_to receive(:read)
      expect(Franchises::Similarity).not_to receive(:similar?)
      expect(described_class.new.unsorted).to eq(number).and be_positive
    end

    it "lists proposals first, then franchises without an entry, then those nobody sorted, then the rest, each by name" do
      sorted("Elden Ring", "main")
      sorted("Deathnote", "side")
      create(:franchise, name: "Zeta", status: "proposed")
      create(:franchise, name: "Sakamoto Days", status: "confirmed", standing: "main", standing_set_by: "anna@example.com", standing_set_at: Time.current)

      expect(described_class.new.rows.map { |row| row.franchise.name }).to eq([ "Zeta", "Sakamoto Days", "Re:Zero", "Deathnote", "Elden Ring" ])
    end
  end

  it "names the shop's entries with a similar name for a franchise without an entry, and none for one that has its entry" do
    near = shop_entry(901, "Sakamoto Day")
    franchise = create(:franchise, name: "Sakamoto Days", status: "confirmed")

    expect(row_of(franchise)).to have_attributes(similar: [ { "id" => near.shop_id, "name" => "Sakamoto Day", "handle" => "sakamoto-day" } ], spelled: [], gone: false, entry: nil)
    expect(row_of(franchise).candidates).to eq(row_of(franchise).similar)
    expect(row_of(Franchise.find_by!(name: "Elden Ring"))).to have_attributes(similar: [], spelled: [], gone: false)
  end

  it "adds the similar entries the latest attempt's own reading found, once each" do
    near = shop_entry(901, "Sakamoto Day")
    franchise = create(:franchise, name: "Sakamoto Days", status: "confirmed")
    FranchisePush.create!(franchise: franchise, franchise_name: "Sakamoto Days", requested_by: "anna@example.com", shop_domain: "test-shop.myshopify.com", status: "similar",
                          detail: "Similar.", started_at: Time.current, finished_at: Time.current,
                          similar_entries: [ { "id" => near.shop_id, "name" => "Sakamoto Day" }, { "id" => "gid://shopify/Metaobject/902", "name" => "Sakamoto", "handle" => "sakamoto", "more" => 1 }, "junk",
                                             # Only an entry a person could say the franchise is: an ID of the shop's, and a name.
                                             { "id" => "903", "name" => "Sakamoto Days Film" }, { "id" => "gid://shopify/Product/904", "name" => "Sakamoto Days Film" },
                                             { "id" => "gid://shopify/Metaobject/905" } ])

    expect(row_of(franchise).similar).to eq(
      [ { "id" => near.shop_id, "name" => "Sakamoto Day", "handle" => "sakamoto-day" }, { "id" => "gid://shopify/Metaobject/902", "name" => "Sakamoto", "handle" => "sakamoto" } ]
    )
  end

  it "lists a franchise linked to an entry the shop no longer shows with those to settle, before the franchises of the shop" do
    gone = create(:franchise, name: "Zeta Saga", status: "confirmed", shopify_metaobject_id: "gid://shopify/Metaobject/970")
    without = create(:franchise, name: "Alpha Saga", status: "confirmed")
    proposed = create(:franchise, name: "Omega Saga", status: "proposed")

    names = described_class.new.rows.map { |row| row.franchise.name }

    expect(names.first(3)).to eq([ proposed.name, without.name, gone.name ])
    expect(names.drop(3)).to eq(names.drop(3).sort_by(&:downcase)).and include("Elden Ring")
  end

  # Review of #115: an entry under a spelling of the franchise was "No entry".
  it "names the shop's entry under the official name or a known spelling as spelled, not as similar, and only while the franchise has no entry" do
    official = shop_entry(910, "Sakamoto Days: The Hitman")
    known = shop_entry(911, "SakaDays")
    franchise = create(:franchise, name: "Sakamoto Days", status: "confirmed")
    franchise.update!(official_name: "Sakamoto Days - The Hitman")
    Franchises::Directory.new.add_alias(franchise, "Saka-Days")

    row = row_of(franchise)
    expect(row.spelled.map { |entry| entry["id"] }).to contain_exactly(official.shop_id, known.shop_id)
    expect(row.similar).to eq([])
    expect(row.candidates).to eq(row.spelled)
    expect(row).not_to be_in_shop

    franchise.update!(shopify_metaobject_id: known.shop_id)
    expect(row_of(franchise)).to have_attributes(spelled: [], similar: [], entry: have_attributes(shop_id: known.shop_id))
  end

  # Review of #115: an entry that was linked and then deleted in Shopify.
  it "says that the entry a franchise is linked to is gone only where the shop was read and the reading has no entry for it" do
    linked = create(:franchise, name: "Chainsaw Man", status: "confirmed", shopify_metaobject_id: "gid://shopify/Metaobject/970")
    expect(row_of(linked)).to have_attributes(gone: true, entry: nil)
    expect(row_of(linked)).to be_in_shop
    expect(row_of(Franchise.find_by!(name: "Elden Ring")).gone).to be(false)
    expect(row_of(create(:franchise, name: "Sakamoto Days")).gone).to be(false)

    # Made again by hand under the franchise's name: the reading has an entry for it.
    shop_entry(971, "Chainsaw Man")
    expect(row_of(linked).gone).to be(false)

    ShopReference.delete_all
    expect(row_of(linked).gone).to be(false)
  end

  it "gives the button a digest of the similar entries the row names: the same for the same entries in any order, another for others" do
    franchise = create(:franchise, name: "Sakamoto Days", status: "confirmed")
    none = row_of(franchise).seen
    shop_entry(901, "Sakamoto Day")
    one = row_of(franchise).seen
    shop_entry(902, "Sakamoto")
    two = row_of(franchise).seen

    expect([ none, one, two ]).to all(match(/\A\h{32}\z/))
    expect([ none, one, two ].uniq.size).to eq(3)
    reversed = row_of(franchise).with(similar: row_of(franchise).similar.reverse)
    expect(reversed.seen).to eq(two)
  end

  # Review of #115: every franchise was read against every entry anew at each load.
  it "reads each name once for the page, however many franchises are compared with however many entries" do
    30.times { |number| shop_entry(1000 + number, "Shop Franchise #{number}") }
    franchises = 5.times.map { |number| create(:franchise, name: "Proposal #{number}", status: "proposed") }
    read = []
    allow(Franchises::Similarity).to receive(:read).and_wrap_original do |original, name|
      read << name if name.is_a?(String)
      original.call(name)
    end

    described_class.new.rows

    expect(read.tally.values.max).to eq(1)
    expect(read).to include("Shop Franchise 0", *franchises.map(&:name))
    expect(read.size).to be <= ShopReference.where(kind: "entry", reference_type: "franchise").count + Franchise.count
  end

  it "says why the page creates no entry in words a person reads, and nothing where it does" do
    expect(described_class.new.not_creating).to eq("the owner's switch for writing to the shop from these pages is off (Settings, SHOPIFY_ADMIN_PUSH_ENABLED)")
    with_env("SHOPIFY_ADMIN_PUSH_ENABLED" => "true") { expect(described_class.new.not_creating).to eq("the app is not connected to a shop") }
    with_env("SHOPIFY_ADMIN_PUSH_ENABLED" => "true", "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "SHOPIFY_ADMIN_TOKEN" => ShopifyHelpers::TOKEN) do
      expect(described_class.new).to be_creates
    end
  end
end
