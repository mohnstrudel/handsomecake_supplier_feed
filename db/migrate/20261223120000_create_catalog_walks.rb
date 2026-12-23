# The supplier's whole catalogue, read from its cards (#114, part 2; owner,
# 2026-12-23; docs/ARCHITECTURE.md, "The catalogue walk").
#
# * catalog_walks: one reading of the catalogue pages from the first to the
#   last, which a person starts and the hourly synchronisation reads on in
#   slices. At most one per supplier is unfinished (open or blocked).
# * catalog_cards: what a card of a catalogue page showed, one row per
#   listing of the supplier, never deleted. No price (the card's price is the
#   deposit), no summary.
#
# Neither has a foreign key to products, and products has none to them: a card
# is no product. It is in no feed, no API answer and no MCP tool.
class CreateCatalogWalks < ActiveRecord::Migration[8.1]
  def change
    create_table :catalog_walks do |t|
      t.references :supplier, null: false, index: false, foreign_key: true
      t.string :status, null: false, default: "open"
      # Who started, resumed and stopped it: what the person gave as BY.
      t.string :started_by, null: false
      t.string :resumed_by
      t.string :stopped_by
      t.datetime :started_at, null: false
      t.datetime :last_read_at
      t.datetime :completed_at
      t.datetime :blocked_at
      t.datetime :resumed_at
      t.datetime :stopped_at
      # The catalogue's address the walk began at, as the adapter gave it then:
      # walks of another address say nothing together.
      t.string :start_url, null: false
      # After the supplier limited the rate: no slice before this moment.
      t.datetime :waits_until
      # Addresses the site gave: the page read last and the one before it.
      t.string :last_page_url
      t.string :previous_page_url
      t.integer :pages_read, null: false, default: 0
      t.integer :slices, null: false, default: 0
      # Slices that found neither page again and began at the first page.
      t.integer :restarts, null: false, default: 0
      t.integer :cards_seen, null: false, default: 0
      # Cards of its pages no ID could be read from: kept nowhere.
      t.integer :cards_not_kept, null: false, default: 0
      t.bigint :lowest_id
      # How many listings the page read last said the catalogue has.
      t.integer :stated_total
      # The class of the last error, and how many slices in a row ended in one.
      t.string :last_error
      t.datetime :last_error_at
      t.integer :errors_in_a_row, null: false, default: 0
      # Counted once, when the walk became complete.
      t.integer :known_not_seen
      t.integer :dates_out_of_order
      t.timestamps

      t.index :supplier_id, unique: true, where: "status IN ('open', 'blocked')", name: "index_catalog_walks_one_unfinished_per_supplier"
      t.index %i[supplier_id completed_at]
      t.check_constraint "status IN ('open', 'complete', 'blocked', 'stopped')", name: "catalog_walks_status_known"
      t.check_constraint "(status = 'complete') = (completed_at IS NOT NULL)", name: "catalog_walks_complete_has_its_time"
      t.check_constraint "(status = 'stopped') = (stopped_at IS NOT NULL)", name: "catalog_walks_stopped_has_its_time"
      t.check_constraint "status <> 'blocked' OR blocked_at IS NOT NULL", name: "catalog_walks_blocked_has_its_time"
    end

    create_table :catalog_cards do |t|
      t.references :supplier, null: false, index: false, foreign_key: true
      t.string :external_id, null: false
      # The listing's address; nil where the card's link is not one of a
      # listing (the card is kept by its ID all the same).
      t.string :url
      t.string :title
      t.string :thumbnail_url
      # The upload time in the address of the card's picture; earlier only.
      t.datetime :first_picture_at
      # The title's marker, where the card's category confirms it.
      t.string :kind
      # The word on the card's button.
      t.string :button
      t.references :first_seen_walk, null: false, index: false, foreign_key: { to_table: :catalog_walks }
      t.references :last_seen_walk, null: false, foreign_key: { to_table: :catalog_walks }
      # The latest complete walk that saw the card, written when it completed.
      t.references :last_complete_walk, foreign_key: { to_table: :catalog_walks }
      t.datetime :last_seen_at, null: false
      t.timestamps

      t.index %i[supplier_id external_id], unique: true
      t.check_constraint "kind IN ('pre_order', 'in_stock')", name: "catalog_cards_kind_known"
      t.check_constraint "button IN ('add_to_cart', 'choose_options', 'out_of_stock')", name: "catalog_cards_button_known"
    end
  end
end
