# The steps that failed because the supplier's CDN had compressed a picture
# again (#120): "Image … changed at the supplier after its content review".
# The picture had not changed. Their attempts start again, so that the
# scheduled run takes these products up by itself: a step that failed with
# attempts left is due (Imports::Pipeline#due_step), and the run takes the
# least recently worked on first, within its limit of products, its time
# and the budgets. Nothing else of the record changes: it stays "failed"
# with its error until a run has dealt with it. No model is asked here, no
# job queued, and no state written.
class RetryStepsGivenUpForARecompressedPicture < ActiveRecord::Migration[8.1]
  MESSAGE = "Image % changed at the supplier after its content review; it has to be reviewed again.".freeze

  def up
    execute(<<~SQL.squish)
      UPDATE import_steps SET attempts = 0
      WHERE status = 'failed' AND attempts > 0 AND error->>'class' = 'Images::Error' AND error->>'message' LIKE #{quote(MESSAGE)}
    SQL
  end

  # The attempts that were counted are not known any more.
  def down; end
end
