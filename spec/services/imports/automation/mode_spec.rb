require "rails_helper"

# What the scheduled run may write now, for the dashboard's mode pill (#77,
# decision H): read from the releases the writers read
# (Imports::Automation::Writer::RELEASES), the shop's name and an
# administrator's stop. It decides nothing. Against the stand-ins only.
RSpec.describe Imports::Automation::Mode do
  # A local of the group, not a constant: a constant written here would be Object's, and every spec's.
  released_by_stage = { "off" => [], "dry_run" => [], "drafts" => %i[draft], "activate" => %i[draft activation] }.freeze

  def settings(stage:, stock:, named:)
    { "IMPORT_AUTOMATION" => stage, "IMPORT_AUTOMATION_STOCK" => stock ? "true" : nil,
      "SHOPIFY_SHOP_DOMAIN" => ShopifyHelpers::SHOP, "IMPORT_AUTOMATION_SHOP" => named ? ShopifyHelpers::SHOP : nil }
  end

  def mode(stage:, stock: false, named: true)
    with_environment(settings(stage: stage, stock: stock, named: named)) { described_class.current }
  end

  released_by_stage.each do |stage, kinds|
    [ false, true ].each do |stock|
      [ true, false ].each do |named|
        [ false, true ].each do |stopped|
          released = stock && stage != "off" ? kinds.take(1) + [ :stock ] + kinds.drop(1) : kinds
          held = if !named then :shop_not_named
          elsif stopped then :stopped
          end

          it "in the stage #{stage}, the stock #{stock ? 'on' : 'off'}, the shop #{named ? 'named' : 'not named'}, #{stopped ? 'stopped' : 'not stopped'}: " \
             "released #{released.inspect}, held #{held.inspect}" do
            AutomationStop.stop!(by: "owner@example.com") if stopped

            current = mode(stage: stage, stock: stock, named: named)

            expect(current).to have_attributes(stage: stage, unknown: nil, released: released, held: held, off?: stage == "off")
            expect(current.writes).to eq(held ? [] : released)
          end
        end
      end
    end
  end

  it "releases what the writers' own table releases, in its order, and nothing it does not name" do
    current = with_environment("IMPORT_AUTOMATION_PRICES" => "true") { mode(stage: "activate", stock: true) }

    expect(current.released).to eq(Imports::Automation::Writer::RELEASES.keys)
    expect(Imports::Automation::Writer::RELEASES.keys).to eq(%i[draft stock prices activation])
    %w[off dry_run drafts activate].product([ true, false ]).each do |stage, stock|
      expect(mode(stage: stage, stock: stock).released - Imports::Automation::Writer::RELEASES.keys).to eq([])
    end
  end

  it "takes a value that is no stage for off, and reports the value, cut" do
    current = mode(stage: "publish-#{'x' * 60}", stock: true)

    expect(current).to have_attributes(stage: "off", released: [], writes: [], off?: true)
    expect(current.unknown).to start_with("publish-xxx").and have_attributes(length: 40)
  end

  it "releases nothing with the stock switch on and the stage off" do
    expect(mode(stage: "off", stock: true)).to have_attributes(released: [], writes: [])
    expect(mode(stage: nil, stock: true)).to have_attributes(stage: "off", unknown: nil, released: [])
  end

  it "does not take another shop's name for the shop's" do
    current = with_environment(settings(stage: "drafts", stock: false, named: true).merge("IMPORT_AUTOMATION_SHOP" => "another-shop.myshopify.com")) { described_class.current }

    expect(current).to have_attributes(released: %i[draft], held: :shop_not_named, writes: [])
  end

  it "gives the writes back once the stop is released, and never more than the stage allows" do
    stop = AutomationStop.stop!(by: "owner@example.com")
    expect(mode(stage: "drafts", stock: true)).to have_attributes(held: :stopped, writes: [])

    stop.release!(by: "owner@example.com")

    expect(mode(stage: "drafts", stock: true)).to have_attributes(held: nil, writes: %i[draft stock])
    expect(mode(stage: "dry_run")).to have_attributes(held: nil, writes: [])
  end

  it "reads and decides nothing: no row is written, and nothing in a run or a writer calls it" do
    expect { mode(stage: "activate", stock: true) }.not_to change { [ AutomationStop.count, Setting.count, SettingChange.count ] }

    callers = Rails.root.glob("{app,lib}/**/*.{rb,rake}").select { |file| file.read.match?(/\bMode\.current\b/) }.map { |file| file.relative_path_from(Rails.root).to_s }
    # The pill of the dashboard and of Products' status bar (#77, PR 3): admin pages that read, no run and no writer.
    # And the sentence of "Take the stock over" that says who writes (#51), and the one after a discount was saved (#30, part 2).
    # And the page "Discounts", which says whether a scheduled run writes one (#16).
    expect(callers - [ "app/controllers/admin/dashboard_controller.rb", "app/controllers/admin/imports_controller.rb", "app/controllers/admin/shop_controller.rb", "app/helpers/admin/stock_take_overs_helper.rb",
                        "app/services/admin/discount_list.rb" ]).to eq([])
  end
end
