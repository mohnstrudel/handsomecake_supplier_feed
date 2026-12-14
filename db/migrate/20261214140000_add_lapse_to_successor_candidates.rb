# A successor proposal lapses when a person pauses or excludes either
# listing, or what it rests on is gone (#71; owner, 2026-12-14). A lapsed
# row keeps why and when (Imports::Successors::Lapse). No row is changed:
# a row that lapsed before has no reason, and none is invented (rule 2),
# which the checks allow.
#
# During the release phase the old code still serves requests. It never
# writes the two columns. Should its step open a row again that the new
# code lapsed minutes before, the check "lapse_of_lapsed" fails that step
# once, and the next run repeats it with the new code.
class AddLapseToSuccessorCandidates < ActiveRecord::Migration[8.1]
  REASONS = %w[
    listing_paused listing_excluded product_paused product_excluded listing_in_shop product_unlinked product_listing_changed
    another_joined listing_gone listing_ruled_out no_longer_candidate
  ].freeze

  def change
    add_column :successor_candidates, :lapse_reason, :string
    add_column :successor_candidates, :lapsed_at, :datetime

    add_check_constraint :successor_candidates, "(lapse_reason IS NULL) = (lapsed_at IS NULL)", name: "successor_candidates_lapse_recorded"
    add_check_constraint :successor_candidates, "lapse_reason IS NULL OR status = 'lapsed'", name: "successor_candidates_lapse_of_lapsed"
    add_check_constraint :successor_candidates, "lapse_reason IS NULL OR lapse_reason IN (#{REASONS.map { |code| "'#{code}'" }.join(', ')})",
                         name: "successor_candidates_lapse_reason_known"
  end
end
