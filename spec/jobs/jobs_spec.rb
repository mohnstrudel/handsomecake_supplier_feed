require "rails_helper"

RSpec.describe "Background jobs" do
  let!(:supplier) { create(:fnc_supplier) }

  before { stub_fnc_robots }

  describe ProductFetchJob do
    let(:product) { create(:product, supplier: supplier, external_id: nil, source_url: fnc_url("messmer"), refetch_requested_at: Time.current) }

    it "fetches and stores the product" do
      stub_fnc_product("messmer")
      described_class.perform_now(product.id)

      expect(product.reload).to have_attributes(extraction_status: "complete", external_id: "21577", refetch_requested_at: nil)
    end

    it "keeps the request queued and records the reason when the supplier refuses access" do
      stub_request(:get, fnc_url("messmer")).to_return(status: 403, body: "Forbidden")

      expect { described_class.perform_now(product.id) }.not_to raise_error
      expect(product.reload.refetch_requested_at).to be_present
      expect(product.last_error).to include("class" => "Http::BlockedError")
      expect(a_request(:get, fnc_url("messmer"))).to have_been_made.once
    end

    it "does nothing for a product that no longer exists" do
      expect { described_class.perform_now(-1) }.not_to raise_error
    end
  end

  describe SupplierSyncJob do
    it "runs a synchronisation attributed to the admin interface" do
      stub_fnc_catalog_pages([ %w[messmer] ])
      stub_fnc_product("messmer")
      described_class.perform_now(supplier.id, mode: "incremental")

      expect(supplier.sync_runs.sole).to have_attributes(trigger: "admin", status: "succeeded", products_created: 1)
    end

    it "ignores inactive suppliers" do
      supplier.update!(active: false)
      described_class.perform_now(supplier.id)

      expect(SyncRun.count).to eq(0)
    end
  end
end
