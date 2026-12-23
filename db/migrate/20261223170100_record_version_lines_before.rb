# The step "version_lines" is new (#117), and a step without a record is due.
# It asks no model and writes import tables only, but a run for every
# prepared product would move the order in which the scheduled run takes
# products up again, for nothing: a product none of whose variants holds a
# letter has no line to write.
#
# Every prepared product whose step "variant_values" succeeded and none of
# whose active variants holds a lettered edition ("A", "Regular A") gets a
# succeeded record of the step with a marker in place of a digest
# (Imports::Steps::ExplainVersions::BEFORE), as #80 did for the image order.
# The step names the marker among its alternate fingerprints only while the
# product has no lettered variant, so the record holds until one gets a
# letter. Its times are those of "variant_values", so that "least recently
# worked on" does not move.
#
# A product with a lettered variant gets no record: the next run of its
# preparation writes its lines once, in the shop or not, by code. A product
# whose "variant_values" has not succeeded runs the step when it gets there.
# A record of the step that exists is left as it is.
class RecordVersionLinesBefore < ActiveRecord::Migration[8.1]
  MARKER = "before-version-lines".freeze
  # A single letter, or an entry that ends with one after a space
  # (Imports::VersionLines.letter_of).
  LETTERED = "^(.*[^[:space:]][[:space:]]+)?[A-Z]$".freeze

  def up
    execute <<~SQL.squish
      INSERT INTO import_steps (prepared_product_id, name, status, input_fingerprint, attempts, result, started_at, finished_at, created_at, updated_at)
      SELECT read.prepared_product_id, 'version_lines', 'succeeded', '#{MARKER}', 1,
             '{"details": {"letters": [], "before": true}, "review": [], "exclusion": [], "notes": []}'::jsonb,
             read.started_at, read.finished_at, read.updated_at, read.updated_at
      FROM import_steps AS read
      WHERE read.name = 'variant_values' AND read.status = 'succeeded'
        AND NOT EXISTS (
          SELECT 1 FROM prepared_variants
          WHERE prepared_variants.prepared_product_id = read.prepared_product_id
            AND prepared_variants.status = 'active' AND prepared_variants.edition ~ '#{LETTERED}'
        )
      ON CONFLICT (prepared_product_id, name) DO NOTHING
    SQL
  end

  # Every record of the step, not only the markers: the code before the
  # step does not know it, and Imports::State would count a record it does
  # not know as a required step that is not done.
  def down
    execute "DELETE FROM import_steps WHERE name = 'version_lines'"
  end
end
