require "rails_helper"

RSpec.describe Imports::Context do
  it "has, for a step that is only asked about, the product and the time, and nothing to ask a model, fetch a file or draw a number with" do
    prepared = create(:prepared_product)

    freeze_time do
      expect(described_class.reading(prepared)).to have_attributes(
        prepared: prepared, product: prepared.supplier_product, now: Time.current, client: nil, workspace: nil, ai_blocker: nil, random: nil, directory: nil, run_key: nil, records: nil
      )
    end
  end
end
