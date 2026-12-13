require "rails_helper"

# The columns of the person's word that a closed listing is sold out (#51
# part 1) are ignored until a later release drops them: while a release
# migrates, the code that still serves requests reads them, so they stay in
# the table, and the new code neither reads nor writes them.
RSpec.describe PreparedProduct do
  it "ignores the columns of the former word that a closed listing is sold out, which the table still has" do
    expect(described_class.column_names).not_to include("listing_sold_out_at", "listing_sold_out_by")
    expect(described_class.connection.column_exists?(:prepared_products, :listing_sold_out_at)).to be(true)
    expect(described_class.connection.column_exists?(:prepared_products, :listing_sold_out_by)).to be(true)
  end
end
