# A wrong password on the confirmation of an owner switch (#76): which
# administrator, and when. Written by FeedSettings::Reauth only; never
# changed or deleted (the database removes the rows of an administrator who
# is deleted).
class ReauthFailure < ApplicationRecord
  belongs_to :admin_user

  before_destroy { raise ActiveRecord::ReadOnlyRecord, "A wrong password is kept as it was counted." }

  def readonly? = persisted?
end
