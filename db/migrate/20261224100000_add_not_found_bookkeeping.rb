# What the distance between two "not found" answers needs to remember (#110).
#
# products.not_found_counted_at: when the last "not found" that counted
# towards NOT_FOUND_THRESHOLD came (Synchronization::NotFoundCount). An
# answer closer to it than four hours is not counted.
#
# suppliers.not_found_held_at and not_found_held_open: when the reading of
# listings not found again (Stock::NotFoundCheck) last found more of them
# open at once than it reads again, and how many; for the rest of that
# business day it reads none.
#
# A listing that is in a run of "not found" answers when this is deployed
# counted its last one at its last request at the latest: that moment is
# taken, so that the next answer counts no earlier than it should.
class AddNotFoundBookkeeping < ActiveRecord::Migration[8.1]
  def up
    add_column :products, :not_found_counted_at, :datetime
    add_column :suppliers, :not_found_held_at, :datetime
    add_column :suppliers, :not_found_held_open, :integer
    execute "UPDATE products SET not_found_counted_at = last_attempted_at WHERE consecutive_not_found > 0 AND delisted_at IS NULL"
  end

  def down
    remove_column :suppliers, :not_found_held_open
    remove_column :suppliers, :not_found_held_at
    remove_column :products, :not_found_counted_at
  end
end
