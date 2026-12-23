require "rails_helper"

# The dashboard's numbers about the supplier catalog (#77): each counted
# once, with the filter of the list it links to.
RSpec.describe Admin::CatalogNumbers do
  let(:now) { Time.utc(2026, 11, 20, 18, 0) }
  let(:supplier) { create(:fnc_supplier) }

  around { |example| travel_to(now) { example.run } }

  def listing(*traits, **attributes) = create(:product, *traits, supplier: supplier, first_seen_at: now - 30.days, **attributes)

  it "has nothing to count in an empty database" do
    expect(described_class.new).to have_attributes(
      total: 0, published: 0, new_today: 0, new_week: 0, pending: 0, failed: 0, missing_images: 0, unknown_price: 0, needs_review: 0, sync_failures_week: 0
    )
  end

  it "counts the listings, and those whose details were extracted" do
    listing(:published)
    listing(:published)
    listing

    expect(described_class.new).to have_attributes(total: 3, published: 2)
  end

  it "counts as new today what was first seen since midnight UTC, to the second" do
    midnight = now.beginning_of_day
    listing(first_seen_at: midnight - 1.second)
    listing(first_seen_at: midnight)
    listing(first_seen_at: midnight + 1.second)

    expect(described_class.new.new_today).to eq(2)
    expect(described_class.new(now: midnight - 1.second).new_today).to eq(3)
  end

  it "counts as new in the last seven days what was first seen within them" do
    listing(first_seen_at: now - 7.days - 1.second)
    listing(first_seen_at: now - 7.days + 1.second)
    listing(first_seen_at: now)

    expect(described_class.new.new_week).to eq(2)
  end

  # #114.
  it "counts by the first picture where a listing has its date: one that is old at first sight is never new" do
    midnight = now.beginning_of_day
    listing(first_seen_at: now, first_picture_at: midnight)
    listing(first_seen_at: now, first_picture_at: midnight - 1.second)
    listing(first_seen_at: now, first_picture_at: now - 7.days - 1.second)
    listing(first_seen_at: now, first_picture_at: now - 1.year)
    # Its pictures were all replaced today; the app has seen it for a month.
    listing(first_picture_at: now)

    expect(described_class.new).to have_attributes(new_today: 1, new_week: 2)
  end

  it "counts the listings that await their details and those whose details could not be read" do
    listing
    listing
    listing(:failed)
    listing(:published)

    expect(described_class.new).to have_attributes(pending: 2, failed: 1)
  end

  it "counts published listings without an image, with an unknown full price, and those flagged for a manual check" do
    priced = listing(:published, needs_review: true)
    create(:product_variant, product: priced, full_price: BigDecimal("609"))
    create(:product_image, product: priced)
    listing(:published)
    listing(needs_review: true)

    numbers = described_class.new

    expect(numbers).to have_attributes(missing_images: 1, unknown_price: 1, needs_review: 2)
    expect(numbers.missing_images).to eq(Product.without_images.count)
    expect(numbers.unknown_price).to eq(Product.with_unknown_full_price.count)
  end

  it "does not count old failures or skipped runs as recent sync failures" do
    create(:sync_run, supplier: supplier, status: "failed", started_at: now - 8.days, finished_at: now - 8.days)
    create(:sync_run, supplier: supplier, status: "skipped", started_at: now, finished_at: now)
    create(:sync_run, supplier: supplier, status: "succeeded", started_at: now, finished_at: now)
    create(:sync_run, supplier: supplier, status: "blocked", started_at: now, finished_at: now)
    create(:sync_run, supplier: supplier, status: "interrupted", started_at: now, finished_at: now)
    create(:sync_run, supplier: supplier, status: "failed", started_at: now - 6.days, finished_at: now - 6.days)

    expect(described_class.new.sync_failures_week).to eq(3)
  end

  it "counts each number once, however often it is asked" do
    listing(:published)
    numbers = described_class.new
    names = %i[total published new_today new_week pending failed missing_images unknown_price needs_review sync_failures_week]

    expect(count_queries { names.each { |name| numbers.public_send(name) } }).to eq(names.size)
    expect(count_queries { names.each { |name| numbers.public_send(name) } }).to eq(0)
  end
end
