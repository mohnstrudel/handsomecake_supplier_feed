require "rails_helper"

# What a reading of the shop's inventory stores is read by the page "Stock
# sync" alone (AGENTS.md, "Whether the shop has a product is asked of a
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
  # One comparison at a time (#165): it asks for the version of every row the
  # comparison is read from, and for nothing that stands in one.
  TURN = "app/services/admin/inventory_turn.rb".freeze
  CONTROLLER = "app/controllers/admin/shop_inventory_controller.rb".freeze
  # The comparison of the older products with the supplier's catalogue is the
  # page's too (#51, the second pull request): its two actions and the
  # vendors' page ask the list, which hands the comparison the products.
  COMPARISON = %w[app/controllers/admin/inventory_decisions_controller.rb app/controllers/admin/inventory_vendors_controller.rb app/helpers/admin/older_products_helper.rb].freeze
  # The stock file (#51, the third pull request) is worked out from the list,
  # and the job asks what a reading says about the latest one. Its writer
  # holds the reading the list has; its rows name the reading they rest on.
  STOCK_FILE = %w[app/controllers/admin/inventory_files_controller.rb app/helpers/admin/inventory_files_helper.rb].freeze
  # "Take in for the stock" (#51, the fourth pull request) hands the products
  # still listed to OlderProducts::TakeIns; its job is told what the page
  # showed and reads the shop itself.
  # "Take the stock over" (the fifth) asks the list for a remark on a variant
  # the shop sells without stock; what is taken over does not rest on it.
  TAKE_INS = %w[app/controllers/admin/stock_take_ins_controller.rb app/controllers/admin/stock_take_overs_controller.rb].freeze
  # The pictures of the comparison (#165): in which order the two readers ask
  # for them is the list's to say. Neither writes a class, a word or a stock.
  PICTURES = %w[app/jobs/shop_pictures_job.rb app/services/synchronization/card_pictures.rb].freeze
  # The model's comparison (#165): the page that says what a run would cost
  # and the run's job ask the list which questions there are.
  MODEL_RUN = %w[app/controllers/admin/inventory_model_controller.rb app/jobs/model_comparison_job.rb].freeze
  STOCK_FILE_MODELS = %w[app/models/inventory_file.rb app/models/inventory_file_row.rb app/models/inventory_confirmation.rb app/models/inventory_header.rb].freeze
  VIEWS = %r{\Aapp/views/admin/(shop_inventory|inventory_vendors|inventory_files|stock_take_ins)/}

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

    expect(without_views(stored)).to eq([ CONTROLLER, JOB, *MODELS, LIST, TURN, "app/models/inventory_file.rb" ].sort)
    # The file's row names its reading, and reads nothing of it.
    expect(sources.fetch("app/models/inventory_file.rb").scan(/^.*ShopInventoryReading.*$/)).to all(match(/\A  belongs_to /))
  end

  it "asks for the versions of the rows a comparison is read from, and for nothing in them" do
    expect(sources.fetch(TURN).scan(/ShopInventory\w+/)).to eq([])
    expect(Admin::InventoryTurn::STAMP.scan(/SELECT (?!\()(.*?) FROM/).flatten.uniq).to eq([ "concat(count(*), ':', sum(hashtextextended(xmin::text || ctid::text, 0)))" ])
  end

  it "has one reader of the variants a reading stores: the page's list" do
    expect(naming(/ShopInventoryItem|shop_inventory_items|\.items\b.*reading|reading\.items/) - MODELS).to eq([ LIST, TURN ])
    # The job and the controller ask for a reading and close it; neither reads a variant of one.
    [ JOB, CONTROLLER ].each { |path| expect(sources.fetch(path)).not_to match(/ShopInventoryItem|\.items\b/) }
  end

  it "has one caller of the list, of the job and of the reading of the shop" do
    expect(without_views(naming(/InventoryList/))).to eq([ CONTROLLER, *COMPARISON, LIST, JOB, STOCK_FILE.first, *TAKE_INS, *PICTURES, *MODEL_RUN ].sort)
    expect(PICTURES.map { |path| sources.fetch(path).scan(/InventoryList\.new.*$/) }).to eq([ [ "InventoryList.new({}, wait: Admin::InventoryTurn::WAIT_OF_JOB).compared_in_order | ShopProduct.taken_in.order(:id).pluck(:shopify_product_id)" ], [ "InventoryList.new({}, wait: Admin::InventoryTurn::WAIT_OF_JOB).cards_in_question.each_with_index.to_h" ] ])
    expect(MODEL_RUN.map { |path| sources.fetch(path).scan(/InventoryList\.new.*$/) }).to eq([ [ "InventoryList.new({})).reading && @list.model_questions" ], [ "InventoryList.new({}, wait: Admin::InventoryTurn::WAIT_OF_JOB)" ] ])
    expect(sources.fetch(JOB).scan(/^.*InventoryList.*$/).map(&:strip)).to eq([ "InventoryFiles::Check.note!(Admin::InventoryList.new({}, reading: reading, wait: Admin::InventoryTurn::WAIT_OF_JOB)) if kept" ])
    expect(naming(/ShopInventoryJob/)).to eq([ CONTROLLER, JOB ].sort)
    expect(naming(/Shopify::Inventory\b|\bInventory\.new/)).to eq([ JOB ])
    expect(sources.fetch(CONTROLLER).scan(/ShopInventoryJob\.\w+/)).to eq(%w[ShopInventoryJob.perform_later])
  end

  it "hands the comparison its products through the list: the comparison names no table of the reading, and the one write beside a reading is when a product was first found" do
    Rails.root.glob("app/services/older_products/*.rb").each { |file| expect(file.read).not_to match(/ShopInventory|shop_inventory|InventoryList/), file.basename.to_s }
    expect([ *COMPARISON, *TAKE_INS ].map { |path| sources.fetch(path) }.join).not_to match(/ShopInventoryReading|ShopInventoryItem|shop_inventory_items|\.items\b/)
    expect(naming(/ShopProductSighting\.note!/)).to eq(%w[app/models/shop_inventory_reading.rb])
    expect(naming(/ShopProductSighting|shop_product_sightings/)).to eq(%w[app/models/shop_inventory_reading.rb app/models/shop_product_sighting.rb app/services/admin/inventory_list.rb app/services/admin/inventory_turn.rb])
  end

  it "keeps the reading out of everything that plans, writes, links or takes over" do
    writers = sources.keys.grep(%r{\Aapp/services/(shopify|stock|imports|discounts|seal|reports|daily|ops)/|\Aapp/jobs/|\Alib/tasks/|\Aapp/models/}) - [ READING, JOB, *MODELS, *STOCK_FILE_MODELS, *PICTURES, *MODEL_RUN ]

    expect(writers.size).to be > 100
    writers.each { |path| expect(sources.fetch(path)).not_to match(/ShopInventory|shop_inventory|InventoryList|Shopify::Inventory\b/), path }
  end

  it "keeps the stock file out of everything that writes to the shop: no caller but its page, and the job for the check" do
    files = sources.keys.grep(%r{\Aapp/services/inventory_files/})

    expect(files.size).to eq(7)
    # storemate_upload.rb asks which readings a stock file names, so that their rows stay (#21).
    expect(without_views(naming(/InventoryFiles::|InventoryFile\b|InventoryFileRow|InventoryConfirmation|InventoryHeader|inventory_files\b/)) - files)
      .to eq([ JOB, *STOCK_FILE.first(1), *STOCK_FILE_MODELS, "app/helpers/admin/navigation_helper.rb", "app/models/storemate_upload.rb", "config/routes.rb" ].sort)
    (files + STOCK_FILE + STOCK_FILE_MODELS + %w[app/services/stock/storemate/shop_units.rb]).each do |path|
      expect(sources.fetch(path)).not_to match(/allow_mutations|allow_writes|Mutations|mutation\b|Seal::|Http::Client|Shopify::Client|perform_later|perform_now|StockEntry|Purchase\.(create|new)|ShopPush/), path
    end
  end

  # And of a product taken in for its stock they are the evidence of a successor listing (#170): that one file reads them, by their fingerprints and addresses.
  EVIDENCE = "app/services/imports/successors/taken_in.rb".freeze

  # A class may rest on a picture (#165): the comparison asks one object of its own, and nothing else does.
  it "keeps the pictures out of everything but their two readers, the comparison, the model's questions, the page and the evidence of a successor listing: nothing that plans or writes names them" do
    own = [ *PICTURES, "app/controllers/admin/inventory_pictures_controller.rb", "app/services/admin/inventory_pictures.rb", "app/services/older_products/pictures.rb", "app/services/older_products/same_pictures.rb", "app/models/card_picture.rb", "app/models/shop_picture.rb", "app/models/shop_picture_reading.rb" ]
    named = naming(/ShopPicture\b|CardPicture\b|ShopPictureReading|shop_pictures\b|card_pictures\b|shop_picture_readings/)
    expect(without_views(named)).to match_array([ *own, EVIDENCE, TURN, "app/services/older_products/model_questions.rb", "app/models/held_back_picture.rb", "lib/tasks/suppliers.rake" ])
    expect(sources.fetch(EVIDENCE).scan(/ShopPicture\.\w+/).uniq).to eq(%w[ShopPicture.where])
    expect(sources.fetch(EVIDENCE)).not_to match(/CardPicture|ShopPictureReading|Http::|Mutations|Ai::|StockEntry|ShopPush|update|create|delete|destroy/)
    expect(naming(/ShopPicturesJob/)).to eq([ "app/controllers/admin/inventory_pictures_controller.rb", PICTURES.first ])
    expect(without_views(naming(/OlderProducts::Pictures/))).to eq([ LIST ])
    expect(naming(/SamePictures/)).to eq(%w[app/services/older_products/classes.rb app/services/older_products/model_questions.rb app/services/older_products/same_pictures.rb])
    expect(naming(/Shopify::Pictures\b/)).to eq([ PICTURES.first ])
    [ *own, "app/services/shopify/pictures.rb", "app/services/images/small_file.rb" ].each do |path|
      expect(sources.fetch(path)).not_to match(/allow_mutations|allow_writes|Mutations|mutation\b|Seal::|Ai::|Decisions|StockEntry|ShopPush/), path
    end
  end

  # What a model says is written to its own two tables (#165), and a person starts each run.
  it "keeps the model's comparison away from the shop, from a person's words and from every other caller" do
    files = sources.keys.select { |path| path.match?(/model_comparison|inventory_model|model_questions|model_answers|ask_model|compare_statue|statue_comparison|compared_pictures/) } - [ "app/models/model_comparison.rb" ]

    expect(files.size).to eq(10)
    files.grep(/\.rb\z/).each { |path| expect(sources.fetch(path)).not_to match(/allow_mutations|allow_writes|Mutations|mutation\b|Seal::|OlderProductDecision|Decisions\b|StockEntry|ShopPush|PreparedProduct/), path }
    expect(naming(/ModelComparisonJob/)).to eq(MODEL_RUN)
    expect(naming(/ModelComparisonRun\.request!|ModelComparisonRun\.create/)).to eq(MODEL_RUN.first(1))
    expect(naming(/ModelComparison\.create|model_comparisons\.create|AskModel\.new/)).to eq(%w[app/jobs/model_comparison_job.rb app/services/older_products/ask_model.rb])
    # What the content review held back on the way is written there as well, and read by the page alone: no class, no plan and no write rests on it.
    expect(naming(/HeldBackPicture\.note!/)).to eq(%w[app/services/older_products/ask_model.rb])
    expect(without_views(naming(/HeldBackPicture|held_back_pictures/))).to match_array(%w[app/models/held_back_picture.rb app/services/older_products/ask_model.rb app/services/older_products/pictures.rb app/services/admin/inventory_list.rb])
    expect(naming(/CompareStatue\.new/)).to eq(%w[app/services/older_products/ask_model.rb])
    expect(Rails.root.join("config/recurring.yml").read).not_to match(/model/i)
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
