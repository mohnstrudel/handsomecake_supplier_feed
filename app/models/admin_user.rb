class AdminUser < ApplicationRecord
  MIN_PASSWORD_LENGTH = 12

  has_secure_password
  has_many :sessions, class_name: "AdminSession", dependent: :destroy

  normalizes :email, with: ->(email) { email.strip.downcase }

  validates :email, presence: true, uniqueness: { case_sensitive: false }, format: { with: URI::MailTo::EMAIL_REGEXP }
  validates :password, length: { minimum: MIN_PASSWORD_LENGTH }, allow_nil: true
end
