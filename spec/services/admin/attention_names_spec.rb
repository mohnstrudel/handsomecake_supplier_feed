require "rails_helper"

# Who waits behind each reason of the dashboard's "Waits for a person"
# (#111): the first of the list its number links to, in that list's order.
RSpec.describe Admin::AttentionNames do
  let(:names) { described_class.new }

  it "gives the first three of the list behind a reason, in the list's order" do
    create_list(:prepared_product, 5, state: "review")
    failed = create(:prepared_product, state: "failed")
    listings = create_list(:product, 4, needs_review: true)

    expect(names.of(:review)).to eq(Admin::ImportList.new({ state: "review" }).scope.first(3)).and have_attributes(size: 3)
    expect(names.of(:failed)).to eq([ failed ])
    expect(names.of(:needs_review).size).to eq(3)
    expect(listings).to include(*names.of(:needs_review))
    expect(names.of(:missing_images).size).to be <= 3
  end

  it "gives the franchises to confirm and those nobody sorted" do
    proposed = create(:franchise, name: "Proposed One", status: "proposed", origin: "model")
    unsorted = create(:franchise, name: "Saga")

    expect(names.of(:franchises_to_confirm)).to eq([ proposed ])
    expect(names.of(:franchises_not_sorted)).to eq([ unsorted ])
  end

  it "knows every reason of the dashboard, and gives none for one that waits for nobody" do
    described_class::LISTS.each_key { |reason| expect(names.of(reason).to_a).to eq([]), reason.to_s }
    expect { names.of(:other) }.to raise_error(KeyError)
  end

  it "reads a name with the same number of queries for three products and for thirty" do
    create_list(:prepared_product, 3, state: "review")
    few = count_queries { described_class.new.of(:review) }
    create_list(:prepared_product, 27, state: "review")

    expect(count_queries { described_class.new.of(:review) }).to eq(few)
  end
end
