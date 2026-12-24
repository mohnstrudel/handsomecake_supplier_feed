require "rails_helper"

# What a reading of the shop's inventory stores is read by the page "Shop
# inventory" alone (AGENTS.md, "Whether the shop has a product is asked of a
# complete reading"; #51): no plan, dry run, write, link or take-over reads
# it, and Shopify::ExistingProducts never does. Who writes reads the shop
# itself. This spec finds every file of the application that names the
# reading, its tables, its job or its list.
RSpec.describe "The readers of the shop's stored inventory" do
  # The page's own files.
  MODELS = %w[app/models/shop_inventory_reading.rb app/models/shop_inventory_item.rb].freeze
  READING = "app/services/shopify/inventory.rb".freeze
  JOB = "app/jobs/shop_inventory_job.rb".freeze
  LIST = "app/services/admin/inventory_list.rb".freeze
  CONTROLLER = "app/controllers/admin/shop_inventory_controller.rb".freeze
  # The comparison of the older products with the supplier's catalogue is the
  # page's too (#51, the second pull request): its two actions and the
  # vendors' page ask the list, which hands the comparison the products.
  COMPARISON = %w[app/controllers/admin/inventory_decisions_controller.rb app/controllers/admin/inventory_vendors_controller.rb app/helpers/admin/older_products_helper.rb].freeze
  VIEWS = %r{\Aapp/views/admin/(shop_inventory|inventory_vendors)/}

  def sources
    @sources ||= %w[app lib config db/seeds.rb].flat_map { |root| File.file?(Rails.root.join(root)) ? [ Rails.root.join(root) ] : Rails.root.glob("#{root}/**/*.{rb,erb,rake,yml,js}") }
                                                .to_h { |file| [ file.relative_path_from(Rails.root).to_s, file.read ] }
  end

  # The files that name it in code: a comment may point to the page from anywhere.
  def naming(pattern)
    sources.select do |path, text|
      code = path.end_with?(".rb", ".rake") ? text.lines.reject { |line| line.strip.start_with?("#") }.join : text
      code.match?(pattern)
    end.keys.sort
  end

  def without_views(paths) = paths.grep_v(VIEWS)

  it "finds the stored rows named by the page's own files and by no other" do
    stored = naming(/ShopInventoryReading|ShopInventoryItem|shop_inventory_readings|shop_inventory_items/)

    expect(without_views(stored)).to eq([ CONTROLLER, JOB, *MODELS, LIST ].sort)
  end

  it "has one reader of the variants a reading stores: the page's list" do
    expect(naming(/ShopInventoryItem|shop_inventory_items|\.items\b.*reading|reading\.items/) - MODELS).to eq([ LIST ])
    # The job and the controller ask for a reading and close it; neither reads a variant of one.
    [ JOB, CONTROLLER ].each { |path| expect(sources.fetch(path)).not_to match(/ShopInventoryItem|\.items\b/) }
  end

  it "has one caller of the list, of the job and of the reading of the shop" do
    expect(without_views(naming(/InventoryList/))).to eq([ CONTROLLER, *COMPARISON, LIST ].sort)
    expect(naming(/ShopInventoryJob/)).to eq([ CONTROLLER, JOB ].sort)
    expect(naming(/Shopify::Inventory\b|\bInventory\.new/)).to eq([ JOB ])
    expect(sources.fetch(CONTROLLER).scan(/ShopInventoryJob\.\w+/)).to eq(%w[ShopInventoryJob.perform_later])
  end

  it "hands the comparison its products through the list: the comparison names no table of the reading, and the one write beside a reading is when a product was first found" do
    Rails.root.glob("app/services/older_products/*.rb").each { |file| expect(file.read).not_to match(/ShopInventory|shop_inventory|InventoryList/), file.basename.to_s }
    expect(COMPARISON.map { |path| sources.fetch(path) }.join).not_to match(/ShopInventoryReading|ShopInventoryItem|shop_inventory_items|\.items\b/)
    expect(naming(/ShopProductSighting\.note!/)).to eq(%w[app/models/shop_inventory_reading.rb])
    expect(naming(/ShopProductSighting|shop_product_sightings/)).to eq(%w[app/models/shop_inventory_reading.rb app/models/shop_product_sighting.rb app/services/admin/inventory_list.rb])
  end

  it "keeps the reading out of everything that plans, writes, links or takes over" do
    writers = sources.keys.grep(%r{\Aapp/services/(shopify|stock|imports|discounts|seal|reports|daily|ops)/|\Aapp/jobs/|\Alib/tasks/|\Aapp/models/}) - [ READING, JOB, *MODELS ]

    expect(writers.size).to be > 100
    writers.each { |path| expect(sources.fetch(path)).not_to match(/ShopInventory|shop_inventory|InventoryList|Shopify::Inventory\b/), path }
  end

  it "builds no writing client and sends no document that changes the shop" do
    [ READING, JOB, LIST, CONTROLLER, *COMPARISON, *MODELS ].each do |path|
      expect(sources.fetch(path)).not_to match(/allow_mutations|allow_writes|Mutations|mutation\b|Seal::|Http::Client|perform_later\((?!reading\.id\))/), path
    end
    expect(Shopify::Document.read_only?(Shopify::Inventory::QUERY)).to be(true)
    expect(sources.fetch(JOB)).to include("Shopify::Inventory.new(client: Shopify::Client.new)")
  end

  it "runs on no schedule: no recurring task, no rake task and no other job starts it" do
    expect(Rails.root.join("config/recurring.yml").read).not_to match(/inventory/i)
    expect(Rails.root.glob("lib/tasks/*.rake").select { |file| file.read.match?(/ShopInventory|Shopify::Inventory\b/) }).to eq([])
  end
end
