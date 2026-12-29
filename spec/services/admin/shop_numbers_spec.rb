require "rails_helper"

# The dashboard's numbers about the shop: from the database alone, counted
# with the filters of the lists they link to, and with the latest push and
# the status last read as the section "Shop" takes them.
RSpec.describe Admin::ShopNumbers do
  let(:now) { Time.utc(2026, 12, 10, 12, 0) }

  around { |example| travel_to(now) { example.run } }

  it "counts with a product in every state" do
    shop_in_every_state(now: now)

    numbers = described_class.new

    expect(numbers).to have_attributes(
      listings: 13, prepared: 13, ready: 5, excluded: 2, in_shop: 7, created: 2, existing: 5, something_open: 3, ready_not_in_shop: 2
    )
    expect(numbers.readings).to have_attributes(statuses: { "DRAFT" => 2, "ACTIVE" => 2, "ARCHIVED" => 1 }, unread: 2, oldest: now - 59.minutes)
    expect(a_request(:any, //)).not_to have_been_made
  end

  it "counts what the lists it links to list" do
    world = shop_in_every_state(now: now)
    numbers = described_class.new
    listed = ->(filter, scope = PreparedProduct.all) { Admin::ShopLinks.prepared(scope, filter).to_a }

    expect(listed.call("yes")).to contain_exactly(*world.values_at(:reviewed, :created, :blocked_now, :refused, :excluded_linked, :relinked, :delisted_linked))
    expect(listed.call("created")).to contain_exactly(world[:created], world[:refused])
    expect(listed.call("open")).to contain_exactly(world[:reviewed], world[:blocked_now], world[:refused])
    expect(listed.call("no", PreparedProduct.in_state("ready"))).to contain_exactly(world[:ready_new], world[:ready_blocked])
    expect([ numbers.in_shop, numbers.created, numbers.something_open, numbers.ready_not_in_shop ]).to eq([ 7, 2, 3, 2 ])
  end

  it "takes the latest push and the status last read as the section Shop does" do
    shop_in_every_state(now: now)
    shops = PreparedProduct.where(id: ShopProduct.select(:prepared_product_id)).map { |prepared| Shopify::Overview.new(prepared) }
    read = shops.select(&:product_status)

    expect(Admin::ShopLinks.prepared(PreparedProduct.all, "open")).to match_array(
      shops.select { |shop| Admin::ShopLinks::OPEN.include?(shop.latest&.status) }.map(&:prepared)
    )
    expect(described_class.new.readings).to have_attributes(
      statuses: read.map(&:product_status).tally, unread: shops.size - read.size, oldest: read.map { |shop| shop.state.read_at }.min
    )
  end

  # #171
  it "counts what the shop no longer has on its own, and neither as in the shop, nor as open, nor by the status it had" do
    in_the_shop("ACTIVE")
    in_the_shop("ACTIVE").tap { |prepared| looked(prepared, :missing) }
    in_the_shop(:missing, state: "excluded")
    numbers = described_class.new

    expect(numbers).to have_attributes(gone: 1, in_shop: 1, created: 1, something_open: 0)
    expect(numbers.readings).to have_attributes(statuses: { "ACTIVE" => 1 }, unread: 0)
    expect(numbers.gone).to eq(Admin::ImportList.new("shop" => "gone").total)
  end

  it "has nothing to count in an empty database" do
    numbers = described_class.new

    expect(numbers).to have_attributes(listings: 0, prepared: 0, ready: 0, excluded: 0, in_shop: 0, something_open: 0, ready_not_in_shop: 0)
    expect(numbers.readings).to have_attributes(statuses: {}, unread: 0, oldest: nil)
  end

  # What the dashboard and Shop import both take from here (#77, PR 2).
  describe "the states, the proposals, the franchises and the stock's reading" do
    it "counts the products in review and the failed ones, with one grouped query for every state" do
      shop_in_every_state(now: now)
      numbers = described_class.new

      expect(count_queries { expect([ numbers.review, numbers.failed, numbers.ready, numbers.excluded, numbers.prepared ]).to eq([ 3, 1, 5, 2, 13 ]) }).to eq(1)
      expect(numbers.states).to eq("new" => 1, "waiting" => 1, "failed" => 1, "review" => 3, "ready" => 5, "excluded" => 2)
      expect(numbers.review).to eq(PreparedProduct.where(state: "review").count)
      expect(numbers.failed).to eq(PreparedProduct.where(state: "failed").count)
    end

    it "counts the prepared products with an open successor proposal, on either side, and no other" do
      supplier = create(:fnc_supplier)
      old, fresh = closed_preorder(supplier: supplier), new_listing(supplier: supplier)
      SuccessorCandidate.create!(prepared_product: old, successor: fresh, product: fresh.supplier_product, former_product: old.supplier_product)
      refused_old, refused_new = closed_preorder(supplier: supplier, character: "Rellana"), new_listing(supplier: supplier, character: "Rellana")
      SuccessorCandidate.create!(prepared_product: refused_old, successor: refused_new, status: "refused", decided_by: "owner@example.com", decided_at: now)

      expect(described_class.new.successors_proposed).to eq(2)
      expect(PreparedProduct.successor_proposed).to contain_exactly(old, fresh)
    end

    it "counts the franchises nobody confirmed yet" do
      create(:franchise)
      create_list(:franchise, 2, status: "proposed", origin: "model")

      expect(described_class.new.franchises_to_confirm).to eq(2)
    end

    # Main or side (#121): the numbers of the distance of side products.
    describe "for the distance of side products" do
      let(:directory) { Franchises::Directory.new }
      let(:side) { create(:franchise, name: "Side Story") }

      def waited(days, **attributes)
        prepared = create(:prepared_product, franchise: side, state: "ready", eligibility: "eligible", **attributes)
        run = ImportRun.create!(stage: "drafts", status: "done", trigger: "cli", started_at: now - 30.days, finished_at: now - 30.days, batch_limit: 1)
        DraftWait.create!(prepared_product: prepared, import_run: run, waiting_since: now - days.days)
        prepared
      end

      it "knows a main franchise only where a person sorted one as main, and asks once" do
        numbers = described_class.new
        expect(count_queries { 2.times { expect(numbers.main_franchise?).to be(false) } }).to eq(1)

        directory.set_standing(side, "side", by: "owner@example.com")
        expect(described_class.new.main_franchise?).to be(false)
        directory.set_standing(side, "main", by: "owner@example.com")
        expect(described_class.new.main_franchise?).to be(true)
      end

      it "knows whether there is any franchise, whatever its sorting" do
        expect(described_class.new.franchises?).to be(false)
        directory.set_standing(side, "side", by: "owner@example.com")
        expect(described_class.new.franchises?).to be(true)
      end

      it "counts the franchises nobody sorted as the page \"Franchises\" does" do
        directory.set_standing(side, "side", by: "owner@example.com")
        create_list(:franchise, 2)
        create(:franchise, status: "proposed", origin: "model")

        expect(described_class.new.franchises_not_sorted).to eq(2).and eq(Admin::FranchiseList.new.tap(&:rows).unsorted)
      end

      it "counts the side products that waited 14 days as the scheduled run's check names them, once" do
        waited(14)
        waited(15)
        waited(13)
        waited(15, hold: "paused")
        waited(15, state: "excluded", eligibility: "excluded")
        waited(15, standing: "main")

        numbers = described_class.new
        expect(numbers.side_waited_out).to eq(2)
        expect(count_queries { expect(numbers.side_waited_out).to eq(2) }).to eq(0)
        expect(Imports::Automation::DraftCheck.new.ids_with("side_waited_out").size).to eq(2)
      end
    end

    it "gives the time the shop's stock was last read for any variant, or nil" do
      expect(described_class.new.stock_read_at).to be_nil

      prepared = stocked_product(skus: %w[messmer-regular messmer-deluxe], managed: true, now: now)
      shop_stated(prepared.shop_variants.first, 2, at: now - 3.hours)
      shop_stated(prepared.shop_variants.second, 1, at: now - 1.hour)
      numbers = described_class.new

      expect(numbers.stock_read_at).to eq(now - 1.hour)
      expect(count_queries { numbers.stock_read_at }).to eq(0)
    end

    it "asks for the stock's reading once, also where there is none" do
      numbers = described_class.new

      expect(count_queries { 2.times { numbers.stock_read_at } }).to eq(1)
    end
  end

  # Shop import's bar (#77, PR 3): the listings nothing is prepared from yet.
  it "counts the published listings that are not delisted and that no prepared product is made from" do
    waiting = create_list(:product, 2, :published)
    create(:product, supplier: waiting.first.supplier, extraction_status: "pending", published_at: nil)
    create(:product, :published, supplier: waiting.first.supplier, delisted_at: now - 1.day)
    create(:prepared_product, supplier_product: create(:product, :published, supplier: waiting.first.supplier))
    # A listing a prepared product took over as an alias counts as prepared too.
    alias_listing = create(:product, :published, supplier: waiting.first.supplier)
    create(:prepared_product, supplier_product: create(:product, :published, supplier: waiting.first.supplier)).sources
      .create!(product: alias_listing, role: "alias", source_url: alias_listing.source_url)
    numbers = described_class.new

    expect(numbers.not_prepared).to eq(2)
    expect(count_queries { numbers.not_prepared }).to eq(0)
  end
end
