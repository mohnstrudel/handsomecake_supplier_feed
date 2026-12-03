require "rails_helper"

RSpec.describe "Factories" do
  %i[supplier fnc_supplier product product_variant product_image product_change sync_run admin_user].each do |name|
    it "builds a valid #{name}" do
      expect(create(name)).to be_persisted
    end
  end

  it "builds a published product" do
    expect(create(:product, :published)).to be_published
  end
end
