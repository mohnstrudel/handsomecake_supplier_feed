class AdminSession < ApplicationRecord
  belongs_to :admin_user

  before_validation { self.last_active_at ||= Time.current }

  scope :active, -> { where(last_active_at: FeedSettings.admin_session_ttl_days.days.ago..) }

  def expired?
    last_active_at < FeedSettings.admin_session_ttl_days.days.ago
  end

  def touch_activity!
    update_column(:last_active_at, Time.current) if last_active_at < 5.minutes.ago
  end
end
