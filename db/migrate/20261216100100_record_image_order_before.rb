# The step "image_order" is new (#80), and a step without a record is due.
# Without this, the first scheduled run after the deploy would take up every
# prepared product, ask a model about each and download its photos again.
# The owner decided (2026-12-16) that products prepared before keep the
# supplier's order: the deploy makes nothing due.
#
# Every prepared product whose analysis succeeded gets a succeeded record of
# the step with a marker in place of a digest
# (Imports::Steps::OrderImages::BEFORE), which the step names among its
# alternate fingerprints, so that the record holds as it is. Its times are
# those of the analysis, so that the scheduled run's "least recently worked
# on" order does not move. A product whose analysis has not succeeded is
# still being prepared and runs the step when it gets there. A record of the
# step that exists is left as it is.
class RecordImageOrderBefore < ActiveRecord::Migration[8.1]
  MARKER = "before-image-order".freeze

  def up
    execute <<~SQL.squish
      INSERT INTO import_steps (prepared_product_id, name, status, input_fingerprint, attempts, result, started_at, finished_at, created_at, updated_at)
      SELECT analysis.prepared_product_id, 'image_order', 'succeeded', '#{MARKER}', 1,
             '{"details": {"ordered": false, "before": true}, "review": [], "exclusion": [], "notes": []}'::jsonb,
             analysis.started_at, analysis.finished_at, analysis.updated_at, analysis.updated_at
      FROM import_steps AS analysis
      WHERE analysis.name = 'analysis' AND analysis.status = 'succeeded'
      ON CONFLICT (prepared_product_id, name) DO NOTHING
    SQL
  end

  def down
    execute "DELETE FROM import_steps WHERE name = 'image_order' AND input_fingerprint = '#{MARKER}'"
  end
end
