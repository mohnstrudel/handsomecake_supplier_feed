require "rails_helper"

# The settings of the scheduled run of the import: the owner's release, and
# the numbers that bound a run.
RSpec.describe FeedSettings do
  describe "the stage of the scheduled run" do
    it "is off unless the owner set one" do
      expect(described_class.import_automation_stage).to eq("off")
      expect(described_class.import_automation_unknown).to be_nil
    end

    it "is dry_run when the owner set it, whatever the case and spacing" do
      with_env("IMPORT_AUTOMATION" => " Dry_Run ") do
        expect(described_class.import_automation_stage).to eq("dry_run")
        expect(described_class.import_automation_unknown).to be_nil
      end
      with_env("IMPORT_AUTOMATION" => "off") { expect(described_class.import_automation_stage).to eq("off") }
    end

    it "is drafts, which creates drafts and activates nothing, when the owner set it, whatever the case and spacing" do
      expect(described_class.import_automation_creates_drafts?).to be(false)
      with_env("IMPORT_AUTOMATION" => " DRAFTS ") do
        expect(described_class.import_automation_stage).to eq("drafts")
        expect(described_class.import_automation_creates_drafts?).to be(true)
        expect(described_class.import_automation_activates?).to be(false)
      end
      %w[off dry_run publish draft yes true].each do |value|
        with_env("IMPORT_AUTOMATION" => value) { expect(described_class.import_automation_creates_drafts?).to be(false) }
      end
    end

    # Owner, 2026-12-17, #29: a fourth stage, which does what drafts does and activates.
    it "is activate, which creates drafts and activates, when the owner set it, whatever the case and spacing" do
      with_env("IMPORT_AUTOMATION" => " Activate ") do
        expect(described_class.import_automation_stage).to eq("activate")
        expect(described_class.import_automation_creates_drafts?).to be(true)
        expect(described_class.import_automation_activates?).to be(true)
      end
      %w[off dry_run drafts publish activated active yes true].each do |value|
        with_env("IMPORT_AUTOMATION" => value) { expect(described_class.import_automation_activates?).to be(false) }
      end
    end

    it "counts anything that is not a stage of this version as off, the stages of later versions included, and keeps the value to say so" do
      %w[publish activated draft on true dry-run].each do |value|
        with_env("IMPORT_AUTOMATION" => value) do
          expect(described_class.import_automation_stage).to eq("off")
          expect(described_class.import_automation_unknown).to eq(value)
        end
      end
      with_env("IMPORT_AUTOMATION" => "x" * 100) { expect(described_class.import_automation_unknown.size).to eq(40) }
    end
  end

  describe "the start date" do
    it "is missing unless it is a date" do
      expect(described_class.import_automation_since).to be_nil
      [ "yesterday", "2026-13-01", "2026-02-30", "10.12.2026", "2026-12-10T08:00" ].each do |value|
        with_env("IMPORT_AUTOMATION_SINCE" => value) { expect(described_class.import_automation_since).to be_nil }
      end
    end

    it "is the day that was given" do
      with_env("IMPORT_AUTOMATION_SINCE" => " 2026-12-10 ") { expect(described_class.import_automation_since).to eq(Date.new(2026, 12, 10)) }
    end
  end

  it "bounds a run: ten products, forty minutes, a dry run a day by default" do
    expect(described_class.import_automation_limit).to eq(10)
    expect(described_class.import_automation_max_runtime_seconds).to eq(2400)
    expect(described_class.import_automation_dry_run_after_hours).to eq(24)
  end

  it "keeps the bounds within reason" do
    with_env("IMPORT_AUTOMATION_LIMIT" => "0", "IMPORT_AUTOMATION_MAX_RUNTIME_SECONDS" => "10", "IMPORT_AUTOMATION_DRY_RUN_AFTER_HOURS" => "0") do
      expect(described_class.import_automation_limit).to eq(1)
      expect(described_class.import_automation_max_runtime_seconds).to eq(60)
      expect(described_class.import_automation_dry_run_after_hours).to eq(1)
    end
    with_env("IMPORT_AUTOMATION_LIMIT" => "5000", "IMPORT_AUTOMATION_MAX_RUNTIME_SECONDS" => "7200", "IMPORT_AUTOMATION_DRY_RUN_AFTER_HOURS" => "1000") do
      expect(described_class.import_automation_limit).to eq(100)
      expect(described_class.import_automation_max_runtime_seconds).to eq(3300)
      expect(described_class.import_automation_dry_run_after_hours).to eq(336)
    end
    with_env("IMPORT_AUTOMATION_LIMIT" => "many") { expect(described_class.import_automation_limit).to eq(10) }
  end

  describe "the shop the scheduled run writes to" do
    let(:configured) { { "SHOPIFY_SHOP_DOMAIN" => "handsome-test.myshopify.com" } }

    it "is not named unless IMPORT_AUTOMATION_SHOP is the configured domain" do
      expect(described_class.import_automation_shop).to be_nil
      expect(described_class.import_automation_shop_named?).to be(false)
      with_env(configured) { expect(described_class.import_automation_shop_named?).to be(false) }
      with_env(configured.merge("IMPORT_AUTOMATION_SHOP" => "another-shop.myshopify.com")) do
        expect(described_class.import_automation_shop).to eq("another-shop.myshopify.com")
        expect(described_class.import_automation_shop_named?).to be(false)
      end
      with_env(configured.merge("IMPORT_AUTOMATION_SHOP" => "handsomecake.com")) { expect(described_class.import_automation_shop).to be_nil }
      with_env("IMPORT_AUTOMATION_SHOP" => "handsome-test.myshopify.com") { expect(described_class.import_automation_shop_named?).to be(false) }
    end

    it "is named with a scheme, a slash, spaces or capitals around the configured domain" do
      with_env(configured.merge("IMPORT_AUTOMATION_SHOP" => " https://Handsome-Test.myshopify.com/ ")) do
        expect(described_class.import_automation_shop).to eq("handsome-test.myshopify.com")
        expect(described_class.import_automation_shop_named?).to be(true)
      end
    end
  end

  describe "the limits of the drafts" do
    it "are 3 a run and 10 a business day unless set, and never none" do
      expect([ described_class.import_automation_drafts_per_run, described_class.import_automation_drafts_per_day ]).to eq([ 3, 10 ])
      with_env("IMPORT_AUTOMATION_DRAFTS_PER_RUN" => "1", "IMPORT_AUTOMATION_DRAFTS_PER_DAY" => "1") do
        expect([ described_class.import_automation_drafts_per_run, described_class.import_automation_drafts_per_day ]).to eq([ 1, 1 ])
      end
      with_env("IMPORT_AUTOMATION_DRAFTS_PER_RUN" => "0", "IMPORT_AUTOMATION_DRAFTS_PER_DAY" => "-4") do
        expect([ described_class.import_automation_drafts_per_run, described_class.import_automation_drafts_per_day ]).to eq([ 1, 1 ])
      end
      with_env("IMPORT_AUTOMATION_DRAFTS_PER_RUN" => "500", "IMPORT_AUTOMATION_DRAFTS_PER_DAY" => "5000") do
        expect([ described_class.import_automation_drafts_per_run, described_class.import_automation_drafts_per_day ]).to eq([ 20, 100 ])
      end
    end
  end

  # The activations (owner, 2026-12-17, #29, decisions B and D): a waiting
  # time and two limits that are never none, and a waiting time never 0.
  describe "the activations" do
    it "wait 48 hours and take 3 a run and 10 a business day unless set, and are never without a limit or a waiting time" do
      expect([ described_class.import_automation_activate_after_hours, described_class.import_automation_activations_per_run,
               described_class.import_automation_activations_per_day ]).to eq([ 48, 3, 10 ])
      with_env("IMPORT_AUTOMATION_ACTIVATE_AFTER_HOURS" => "1", "IMPORT_AUTOMATION_ACTIVATIONS_PER_RUN" => "1", "IMPORT_AUTOMATION_ACTIVATIONS_PER_DAY" => "1") do
        expect([ described_class.import_automation_activate_after_hours, described_class.import_automation_activations_per_run,
                 described_class.import_automation_activations_per_day ]).to eq([ 1, 1, 1 ])
      end
      with_env("IMPORT_AUTOMATION_ACTIVATE_AFTER_HOURS" => "0", "IMPORT_AUTOMATION_ACTIVATIONS_PER_RUN" => "0", "IMPORT_AUTOMATION_ACTIVATIONS_PER_DAY" => "-1") do
        expect([ described_class.import_automation_activate_after_hours, described_class.import_automation_activations_per_run,
                 described_class.import_automation_activations_per_day ]).to eq([ 1, 1, 1 ])
      end
      with_env("IMPORT_AUTOMATION_ACTIVATE_AFTER_HOURS" => "9999", "IMPORT_AUTOMATION_ACTIVATIONS_PER_RUN" => "500", "IMPORT_AUTOMATION_ACTIVATIONS_PER_DAY" => "5000") do
        expect([ described_class.import_automation_activate_after_hours, described_class.import_automation_activations_per_run,
                 described_class.import_automation_activations_per_day ]).to eq([ 336, 20, 100 ])
      end
    end
  end

  # The stock by itself (#30): an owner switch read strictly, which needs a
  # stage that runs, and two limits that are never none.
  describe "the stock" do
    it "is kept only where the switch is exactly true and the stage runs" do
      expect([ described_class.import_automation_stock?, described_class.import_automation_keeps_stock? ]).to eq([ false, false ])
      { "true" => true, " TRUE " => true, "yes" => false, "1" => false, "on" => false, "false" => false, "" => false }.each do |value, on|
        with_env("IMPORT_AUTOMATION_STOCK" => value, "IMPORT_AUTOMATION" => "dry_run") do
          expect([ described_class.import_automation_stock?, described_class.import_automation_keeps_stock? ]).to eq([ on, on ]), value
        end
      end
      { "dry_run" => true, "drafts" => true, "activate" => true, "off" => false, "publish" => false, nil => false }.each do |stage, keeps|
        with_env("IMPORT_AUTOMATION_STOCK" => "true", "IMPORT_AUTOMATION" => stage) do
          expect(described_class.import_automation_keeps_stock?).to eq(keeps), stage.inspect
        end
      end
    end

    it "has the limits 10 a run and 40 a business day unless set, and never none" do
      expect([ described_class.import_automation_stock_per_run, described_class.import_automation_stock_per_day ]).to eq([ 10, 40 ])
      with_env("IMPORT_AUTOMATION_STOCK_PER_RUN" => "1", "IMPORT_AUTOMATION_STOCK_PER_DAY" => "1") do
        expect([ described_class.import_automation_stock_per_run, described_class.import_automation_stock_per_day ]).to eq([ 1, 1 ])
      end
      with_env("IMPORT_AUTOMATION_STOCK_PER_RUN" => "0", "IMPORT_AUTOMATION_STOCK_PER_DAY" => "-4") do
        expect([ described_class.import_automation_stock_per_run, described_class.import_automation_stock_per_day ]).to eq([ 1, 1 ])
      end
      with_env("IMPORT_AUTOMATION_STOCK_PER_RUN" => "500", "IMPORT_AUTOMATION_STOCK_PER_DAY" => "5000") do
        expect([ described_class.import_automation_stock_per_run, described_class.import_automation_stock_per_day ]).to eq([ 50, 500 ])
      end
    end
  end

  describe "the values a model named" do
    it "hold a product back unless the owner set the switch" do
      expect(described_class.import_automation_model_variants?).to be(false)
      with_env("IMPORT_AUTOMATION_MODEL_VARIANTS" => "true") { expect(described_class.import_automation_model_variants?).to be(true) }
    end
  end
end
