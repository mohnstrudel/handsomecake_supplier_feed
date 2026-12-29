require "rails_helper"

# The states of the column "Shop" as the database works them out for the tabs
# of the supplier catalog (#171), beside what a row says of the same listing.
RSpec.describe Admin::ShopStates do
  include Admin::ShopLinksHelper

  let(:outlook) { Admin::ShopOutlook.new }
  let(:states) { described_class.new(planned: -> { outlook.planned_ids }) }

  # { listing ID => the state its row shows }, by the readers of the row.
  def rows
    entries = Admin::ShopLinks.for(Product.all.to_a)
    said = outlook.for(entries.values)
    entries.transform_values { |entry| shop_state(entry, said[entry.prepared_product_id]) }
  end

  def listed(state) = states.products(Product.all, state).ids

  it "names every state a row has a ring for, once" do
    expect(described_class::ALL).to match_array(Admin::ShopLinksHelper::MARKS.keys)
    expect(described_class::ALL.uniq).to eq(described_class::ALL)
  end

  it "says of every listing what its row says, in the counts and in the lists" do
    while_creating_drafts do
      world = a_listing_in_every_state
      # Cases between two states: what the row decides first, the database decides first.
      in_the_shop("SOMETHING_NEW")
      in_the_shop("ACTIVE", hold: "paused")
      in_the_shop("DRAFT", hold: "excluded")
      in_the_shop(:missing, hold: "paused")
      in_the_shop(:missing, state: "excluded")
      in_the_shop(:missing, hold: "excluded")
      in_the_shop(:missing, state: "review")
      # Linked anew: what was read of the product before says nothing of this one.
      in_the_shop(nil).tap { |prepared| looked(prepared, "ACTIVE", shop_id: "gid://shopify/Product/1") }
      in_the_shop(nil).tap { |prepared| looked(prepared, :missing, shop_id: "gid://shopify/Product/2") }
      ready_unlinked(hold: "excluded")
      create(:prepared_product, state: "new")
      # A second listing of a product, and a product that is no listing's first.
      create(:product, :published).tap { |other| world["active"].then { |listing| Imports::Intake.linked(listing).sources.create!(product: other, role: "alias", source_url: other.source_url) } }

      said = rows
      expect(said.slice(*world.values.map(&:id))).to eq(world.to_h { |state, listing| [ listing.id, state ] })
      expect(states.counts(Product.all)).to eq(said.values.tally)
      described_class::ALL.each { |state| expect(listed(state)).to match_array(said.filter_map { |id, own| id if own == state }), state }
    end
  end

  it "calls no product planned while the scheduled run creates none" do
    prepared = ready_unlinked

    expect(states.counts(Product.all)).to eq("waits" => 1)
    expect(listed("waits")).to eq([ prepared.supplier_product.id ])
    expect(listed("planned")).to be_empty
  end

  it "counts and lists within a scope, also a searched one, and refuses a state it does not know" do
    draft = in_the_shop("DRAFT").supplier_product
    in_the_shop("DRAFT")

    expect(states.counts(Product.where(id: draft.id))).to eq("draft" => 1)
    expect(states.counts(Product.search(draft.original_title)).fetch("draft")).to be >= 1
    expect(states.products(Product.where(id: draft.id), "draft", "active")).to eq([ draft ])
    expect { states.products(Product.all, "active", "sold") }.to raise_error(ArgumentError, /sold/)
  end

  # The scheduled run's line is walked only for what it decides.
  it "asks which products are planned only where the state depends on it, and once" do
    asked = 0
    states = described_class.new(planned: -> { (asked += 1) && [] })

    states.products(Product.all, "active", "draft").to_a
    expect(asked).to eq(0)
    2.times { states.counts(Product.all) }
    states.products(Product.all, "waits").to_a
    expect(asked).to eq(1)
  end

  it "counts in one query, whatever the number of listings" do
    3.times { in_the_shop("ACTIVE") }
    few = count_queries { described_class.new(planned: -> { [] }).counts(Product.all) }
    9.times { in_the_shop(:missing) }

    expect([ few, count_queries { described_class.new(planned: -> { [] }).counts(Product.all) } ]).to eq([ 1, 1 ])
  end
end
