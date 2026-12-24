require "rails_helper"

# Main or side (#121): whether a prepared product is a main or a side
# product, and whose word that is. The one reader.
RSpec.describe Imports::Standing do
  def franchise(standing = nil, **more)
    create(:franchise, **more).tap { |made| Franchises::Directory.new.set_standing(made, standing, by: "anna@example.com") if standing }
  end

  def of(prepared) = described_class.of(prepared).then { |reading| [ reading.value, reading.basis ] }

  it "follows the franchise a person sorted" do
    expect(of(create(:prepared_product, franchise: franchise("main")))).to eq(%w[main franchise])
    expect(of(create(:prepared_product, franchise: franchise("side")))).to eq(%w[side franchise])
  end

  it "counts a franchise nobody sorted, and a product without a franchise, as side, and says that nobody said so" do
    unsorted = described_class.of(create(:prepared_product, franchise: franchise))
    without = described_class.of(create(:prepared_product, franchise: nil))

    expect([ unsorted.value, unsorted.basis, unsorted.unsaid? ]).to eq([ "side", "not_sorted", true ])
    expect([ without.value, without.basis, without.unsaid? ]).to eq([ "side", "no_franchise", true ])
    expect(described_class.of(create(:prepared_product, franchise: franchise("side"))).unsaid?).to be(false)
  end

  it "takes the product's own word before its franchise's, in both directions and without a franchise" do
    expect(of(create(:prepared_product, franchise: franchise("main"), standing: "side"))).to eq(%w[side product])
    expect(of(create(:prepared_product, franchise: franchise("side"), standing: "main"))).to eq(%w[main product])
    expect(of(create(:prepared_product, franchise: franchise, standing: "main"))).to eq(%w[main product])
    expect(of(create(:prepared_product, franchise: nil, standing: "main"))).to eq(%w[main product])
  end

  it "says main? and side? of a reading" do
    expect(described_class.of(create(:prepared_product, franchise: franchise("main")))).to have_attributes(main?: true, side?: false)
    expect(described_class.of(create(:prepared_product, franchise: nil))).to have_attributes(main?: false, side?: true)
  end

  it "says what a product of a franchise follows, without a product" do
    expect(described_class.follows(franchise("main")).value).to eq("main")
    expect(described_class.follows(nil).basis).to eq("no_franchise")
  end

  it "knows a main franchise only once a person said so of one" do
    franchise
    franchise("side")
    create(:prepared_product, franchise: nil, standing: "main")
    expect(described_class.any_main?).to be(false)

    franchise("main")
    expect(described_class.any_main?).to be(true)
  end

  it "proposes main from five of the shop's products on, side below, and side where nothing is known" do
    expect([ nil, 0, 4, 5, 60 ].map { |count| described_class.proposal(count) }).to eq(%w[side side side main main])
    expect(described_class::PROPOSE_MAIN_FROM).to eq(5)
  end

  it "accepts no third value: the models and the database refuse one" do
    expect(build(:franchise, standing: "other")).not_to be_valid
    expect(build(:prepared_product, standing: "other")).not_to be_valid
    made = franchise
    refused = ->(record, **values) { ActiveRecord::Base.transaction(requires_new: true) { record.update_columns(**values) } }
    expect { refused.call(made, standing: "other", standing_set_by: "a", standing_set_at: Time.current) }.to raise_error(ActiveRecord::StatementInvalid, /franchises_standing_known/)
    expect { refused.call(made, standing: "main") }.to raise_error(ActiveRecord::StatementInvalid, /franchises_standing_says_who/)
    expect { refused.call(create(:prepared_product), standing: "other") }.to raise_error(ActiveRecord::StatementInvalid, /prepared_products_standing_known/)
  end

  # AGENTS.md: the standing is the import layer's and a person's. It is in
  # no step's input, is not sent to the shop and reaches neither the API,
  # the feeds nor the MCP endpoint; and nothing but a person's save sets it.
  describe "where it is read and written" do
    def sources(*globs) = globs.flat_map { |glob| Rails.root.glob(glob) }.to_h { |path| [ path.relative_path_from(Rails.root).to_s, path.read ] }

    it "is named in no step, plan, mutation, serializer, feed or MCP tool" do
      apart = sources("app/services/imports/steps/**/*.rb", "app/services/imports/pipeline.rb", "app/services/shopify/**/*.rb", "app/serializers/**/*.rb",
                      "app/services/feeds/**/*.rb", "app/services/feed_mcp/**/*.rb", "app/services/api/**/*.rb", "app/controllers/api/**/*.rb",
                      "app/services/ai/**/*.rb", "app/services/synchronization/**/*.rb")
      expect(apart.size).to be > 50
      expect(apart.select { |_path, source| source.match?(/\bstanding\b/i) }.keys).to eq([])
    end

    it "is written by the directory and by a decision alone, and by no migration, seed, task or reading of the shop" do
      writers = sources("app/**/*.rb", "lib/**/*.{rb,rake}", "db/seeds.rb", "db/migrate/*.rb")
                .select { |_path, source| source.match?(/\b(update|update_all|update_columns?|insert_all|upsert_all)!?\([^\n]*\bstanding:|\.standing = |SET standing/) }.keys
      expect(writers).to contain_exactly("app/services/franchises/directory.rb", "app/services/imports/decisions.rb")
      expect(Rails.root.join("app/services/franchises/shop_sync.rb").read).not_to match(/standing/)
    end
  end
end
