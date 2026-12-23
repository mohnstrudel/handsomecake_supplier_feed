require "rails_helper"

# A card of the catalogue walk is no product (#114, part 2; AGENTS.md,
# "Changing the synchronisation"): it reaches no feed, no API answer, no MCP
# tool, no preparation and no count of "new", it has no key to products, and
# one place writes it.
RSpec.describe "The catalogue's cards stay apart" do
  def names = /CatalogCard|CatalogWalk|CatalogueWalk|catalog_cards|catalog_walks/

  def sources(*patterns) = patterns.flat_map { |pattern| Rails.root.glob(pattern) }
  def relative(files) = files.map { |file| file.relative_path_from(Rails.root).to_s }.sort

  it "are named by nothing that delivers, prepares or counts new listings" do
    delivering = sources(
      "app/controllers/api/**/*", "app/serializers/**/*", "app/services/api/**/*", "app/controllers/feeds_controller.rb", "app/services/feeds/**/*",
      "app/views/feeds/**/*", "app/controllers/mcp_controller.rb", "app/services/feed_mcp/**/*", "app/controllers/oauth/**/*",
      "app/services/imports/**/*", "app/services/ai/**/*", "app/jobs/**/*", "app/services/reports/**/*", "app/services/daily/**/*",
      "app/services/admin/catalog_list.rb", "app/services/admin/catalog_numbers.rb", "app/controllers/admin/dashboard_controller.rb",
      "app/views/admin/dashboard/**/*", "app/models/product*.rb", "config/recurring.yml", "docs/openapi.yaml"
    ).select(&:file?)

    expect(delivering.size).to be > 100
    expect(relative(delivering.select { |file| file.read.match?(names) })).to eq([])
  end

  # A line that applies a writing method of Active Record to a card, a walk
  # or their models. Readers come and go (#51 reads the cards); a writer is
  # one of these.
  it "and the walks are written by the walk, and by nothing else" do
    writing = /(?:CatalogCard|CatalogWalk|catalog_cards|catalog_walks|\bwalk|\bcard)\b.*\.(?:upsert(?:_all)?|insert(?:_all)?|update_all|update_columns?|delete_all|destroy_all|create!?|update!?|save!?|delete|destroy!?|increment!?|touch)\b/
    code = sources("app/**/*.{rb,erb}", "lib/**/*.{rb,rake}", "db/seeds.rb")
    writers = code.select { |file| file.read.match?(names) && file.each_line.any? { |line| line.match?(writing) } }

    expect(relative(writers)).to eq(%w[app/services/synchronization/catalogue_walk.rb app/services/synchronization/catalogue_walk/cards.rb])
  end

  # What a walk's own model changes of it has two kinds of caller: a person,
  # through the task, starts, stops and resumes; the walk blocks and waits.
  # No page, no job and no schedule does either.
  it "are started, stopped and resumed by the task alone, and blocked by the walk alone" do
    code = sources("app/**/*.{rb,erb}", "lib/**/*.{rb,rake}", "config/**/*.{rb,yml}", "db/seeds.rb").reject { |file| file.to_s.end_with?("app/models/catalog_walk.rb") }
    callers = ->(methods) { relative(code.select { |file| file.read.match?(names) && file.read.match?(/\.(?:#{methods})\(/) }) }

    expect(callers.call("start!|stop!|resume!")).to eq(%w[lib/tasks/suppliers.rake])
    expect(callers.call("block!|wait!")).to eq(%w[app/services/synchronization/catalogue_walk.rb])
  end

  it "have no key to products, and products none to them" do
    connection = ActiveRecord::Base.connection
    keys = %w[catalog_cards catalog_walks].flat_map { |table| connection.foreign_keys(table).map(&:to_table) }
    inbound = connection.tables.flat_map { |table| connection.foreign_keys(table).select { |key| %w[catalog_cards catalog_walks].include?(key.to_table) }.map { table } }

    expect(keys.uniq).to match_array(%w[catalog_walks suppliers])
    expect(inbound.uniq).to eq([ "catalog_cards" ])
    expect(CatalogCard.column_names + CatalogWalk.column_names).not_to include("product_id")
    expect(Product.reflect_on_all_associations.map(&:name) & %i[catalog_card catalog_cards card cards]).to be_empty
    expect(Supplier.reflect_on_all_associations.map(&:name) & %i[catalog_cards catalog_walks]).to be_empty
  end

  it "become no product, no change and nothing a feed reader gets, whatever the walk read" do
    supplier = create(:fnc_supplier)
    stub_fnc_robots
    stub_walk_catalogue([ [ 110, 109 ], [ 108, 107 ] ])
    travel_to(Time.utc(2026, 12, 23, 10, 1)) do
      Synchronization::CatalogueWalk.new(supplier, CatalogWalk.start!(supplier, by: "spec"), clock: walk_clock).call
    end

    expect(CatalogCard.count).to eq(4)
    expect([ Product.count, ProductChange.count, PreparedProduct.count, SyncRun.count ]).to eq([ 0, 0, 0, 0 ])
    expect(Api::ProductQuery.new.scope.count).to eq(0)
    expect(Admin::CatalogNumbers.new.new_today).to eq(0)
  end

  it "carry no price and no number of units" do
    expect(CatalogCard.column_names.grep(/price|deposit|stock|quantity|units|summary|balance/)).to be_empty
  end
end
