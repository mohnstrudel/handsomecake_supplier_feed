# How often a reading asked for a picture of the shop (#165): one that was not
# answered is asked for again within the same reading, a few times.
class CountTheAttemptsAtShopPictures < ActiveRecord::Migration[8.1]
  def change
    add_column :shop_pictures, :attempts, :integer, null: false, default: 0
  end
end
