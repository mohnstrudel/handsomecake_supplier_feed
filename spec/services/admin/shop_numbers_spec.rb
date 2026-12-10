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

  it "has nothing to count in an empty database" do
    numbers = described_class.new

    expect(numbers).to have_attributes(listings: 0, prepared: 0, ready: 0, excluded: 0, in_shop: 0, something_open: 0, ready_not_in_shop: 0)
    expect(numbers.readings).to have_attributes(statuses: {}, unread: 0, oldest: nil)
  end
end
