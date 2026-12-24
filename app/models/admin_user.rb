class AdminUser < ApplicationRecord
  MIN_PASSWORD_LENGTH = 12

  # The grounds of the admin interface (docs/design/README.md, "The ground"):
  # a person's own taste, no setting. The six colours of each stand in
  # tokens.css, under body[data-ground].
  GROUNDS = %w[cream sage mist].freeze

  has_secure_password
  has_many :sessions, class_name: "AdminSession", dependent: :destroy
  # Access this administrator granted to OAuth clients (MCP). It ends with the
  # account, and with the password: whoever resets a password after a
  # compromise expects everything that was authorised with it to stop.
  has_many :oauth_access_grants, class_name: "Doorkeeper::AccessGrant", foreign_key: :resource_owner_id, dependent: :delete_all, inverse_of: false
  has_many :oauth_access_tokens, class_name: "Doorkeeper::AccessToken", foreign_key: :resource_owner_id, dependent: :delete_all, inverse_of: false

  normalizes :email, with: ->(email) { email.strip.downcase }

  validates :email, presence: true, uniqueness: { case_sensitive: false }, format: { with: URI::MailTo::EMAIL_REGEXP }
  validates :password, length: { minimum: MIN_PASSWORD_LENGTH }, allow_nil: true
  validates :ground, inclusion: { in: GROUNDS }

  after_update :revoke_oauth_access!, if: :saved_change_to_password_digest?

  def revoke_oauth_access!
    now = Time.current
    oauth_access_grants.where(revoked_at: nil).update_all(revoked_at: now)
    oauth_access_tokens.where(revoked_at: nil).update_all(revoked_at: now)
  end
end
