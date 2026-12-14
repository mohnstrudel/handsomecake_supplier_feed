# A successor listing may be joined by itself on the same title (owner,
# 2026-12-13, on #68: "first compare the title, and where there is doubt,
# the photos in a second step"). The check of what a join rests on learns
# the new carrier. It is replaced in the migration's transaction, so there is
# no moment without it; no row is changed, and the old code, which still
# serves requests during the release phase, never writes the new value. A
# rollback fails once a row was joined on the title.
class AllowSameTitleInSuccessorCandidates < ActiveRecord::Migration[8.1]
  BEFORE = "carried_by IS NULL OR carried_by IN ('identical_photos', 'similar_photos', 'model', 'person')".freeze
  AFTER = "carried_by IS NULL OR carried_by IN ('same_title', 'identical_photos', 'similar_photos', 'model', 'person')".freeze

  def change
    remove_check_constraint :successor_candidates, BEFORE, name: "successor_candidates_carried_by_known"
    add_check_constraint :successor_candidates, AFTER, name: "successor_candidates_carried_by_known"
  end
end
