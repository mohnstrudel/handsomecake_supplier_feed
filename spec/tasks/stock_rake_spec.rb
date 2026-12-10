require "rails_helper"
require "rake"

RSpec.describe "rake stock:*" do
  let!(:supplier) { create(:fnc_supplier) }

  before(:all) do
    Rake.application = Rake::Application.new
    Rails.application.load_tasks
  end

  before { Rake::Task.tasks.each(&:reenable) }

  def invoke(task, *arguments, env: {})
    output = StringIO.new
    original_stdout = $stdout
    original_env = env.keys.to_h { |key| [ key, ENV[key] ] }
    env.each { |key, value| ENV[key] = value }
    $stdout = output
    Rake::Task[task].reenable
    Rake::Task[task].invoke(*arguments)
    output.string
  ensure
    $stdout = original_stdout
    original_env&.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
  end

  describe "stock:check_suppliers" do
    before do
      stub_fnc_robots
      stub_fnc_catalog_pages([ %w[messmer yagami] ])
      stub_fnc_product("messmer")
      stub_fnc_product("yagami")
      Synchronization::Runner.new(supplier, mode: "incremental", trigger: "spec").call
    end

    it "reads the prepared products' listings that are due, through the synchronisation" do
      Imports::Intake.call(supplier.products.find_by!(external_id: fnc_id("yagami")))
      supplier.products.update_all(last_scraped_at: 2.days.ago)

      output = invoke("stock:check_suppliers")

      expect(output).to match(/fnc\s+succeeded\s+read=1 updated=0 unchanged=1 failed=0/)
      expect(supplier.sync_runs.order(:id).last).to have_attributes(mode: "refresh", trigger: "cli")
    end

    it "says when nothing is due" do
      expect(invoke("stock:check_suppliers")).to eq("No listing is due.\n")
    end
  end

  describe "stock:purchases" do
    let!(:prepared) { stocked_product(skus: %w[messmer-regular], origin: "created", managed: true) }
    let(:file) { Rails.root.join("tmp", "purchases-#{SecureRandom.hex(4)}.csv") }

    before { File.write(file, "shopify_variant_id,amount,purchase_date,order_reference\n#{prepared.shop_variants.sole.number},3,#{Date.current.iso8601},SM-1\n") }
    after { FileUtils.rm_f(file) }

    it "is a dry run unless told to write" do
      output = invoke("stock:purchases", env: { "FILE" => file.to_s })

      expect(output).to include("line 2    new        messmer-regular", "1 rows: 1 new", "A dry run: nothing was recorded.")
      expect(Purchase.count).to eq(0)
    end

    it "records the new rows with the name of who said so" do
      output = invoke("stock:purchases", env: { "FILE" => file.to_s, "WRITE" => "yes", "BY" => "owner@example.com" })

      expect(output).to include("1 rows: 1 written")
      expect(Purchase.sole).to have_attributes(quantity: 3, source: "file", entered_by: "owner@example.com")
    end

    it "needs a name to write" do
      expect { invoke("stock:purchases", env: { "FILE" => file.to_s, "WRITE" => "yes", "BY" => "" }) }.to raise_error(SystemExit)
      expect(Purchase.count).to eq(0)
    end
  end
end
