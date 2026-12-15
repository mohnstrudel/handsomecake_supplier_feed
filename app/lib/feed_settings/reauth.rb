module FeedSettings
  # The password an owner gives again to change an owner switch (owner,
  # 2026-12-15), checked by FeedSettings::Save. Wrong passwords are counted
  # in the database (table reauth_failures), per administrator, so that
  # every process and dyno sees the same count and a restart does not reset
  # it: after LIMIT wrong ones within WINDOW the next attempt is refused
  # before the password is checked at all, the right one included. A right
  # password adds nothing and takes nothing away. The password is never
  # stored, logged or shown; the events carry the administrator's ID alone.
  module Reauth
    LIMIT = 5
    WINDOW = 15.minutes
    WRONG = "The password is not right. Nothing was saved.".freeze
    LOCKED = "Too many wrong passwords in #{WINDOW.in_minutes.to_i} minutes: try again later. Nothing was saved.".freeze
    MESSAGES = [ WRONG, LOCKED ].freeze

    module_function

    def locked?(admin, now: Time.current) = failures(admin, now).count >= LIMIT

    # :ok, :wrong (counted) or :locked (not checked).
    def check(admin, password)
      if locked?(admin)
        EventLog.warn("settings.reauth_locked", admin: admin.id)
        return :locked
      end
      return :ok if password.is_a?(String) && !password.empty? && admin.authenticate(password)

      ReauthFailure.create!(admin_user_id: admin.id, created_at: Time.current)
      EventLog.warn("settings.reauth_failed", admin: admin.id)
      :wrong
    end

    def message(outcome) = { wrong: WRONG, locked: LOCKED }[outcome]

    def failures(admin, now) = ReauthFailure.where(admin_user_id: admin.id).where("created_at > ?", now - WINDOW)
  end
end
