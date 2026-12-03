class Supplier < ApplicationRecord
  ROBOTS_POLICIES = %w[enforce permission_granted].freeze

  has_many :products, dependent: :restrict_with_exception
  has_many :sync_runs, dependent: :destroy

  validates :name, :adapter, presence: true
  validates :slug, presence: true, uniqueness: true, format: { with: /\A[a-z0-9][a-z0-9_-]*\z/ }
  validates :base_url, presence: true
  validate :base_url_must_be_https
  validate :robots_policy_must_be_known

  scope :active, -> { where(active: true) }

  def to_param = slug

  def adapter_instance(**options)
    Suppliers::Registry.build(self, **options)
  end

  def setting(key, default = nil)
    value = configuration[key.to_s]
    value.nil? ? default : value
  end

  def host
    URI.parse(base_url).host&.downcase
  rescue URI::InvalidURIError
    nil
  end

  # Hosts the HTTP client may contact on behalf of this supplier.
  def allowed_hosts
    ([ host ] + Array(configuration["allowed_hosts"])).compact.map(&:downcase).uniq
  end

  def robots_policy
    configuration["robots_policy"].presence || "enforce"
  end

  def robots_permission_granted? = robots_policy == "permission_granted"

  def min_request_interval
    (setting("min_request_interval_seconds") || FeedSettings.default_request_interval).to_f
  end

  def checkpoint
    Synchronization::Checkpoint.new(last_sync_checkpoint)
  end

  private

  def base_url_must_be_https
    uri = URI.parse(base_url.to_s)
    errors.add(:base_url, "must be an absolute https URL") unless uri.is_a?(URI::HTTPS) && uri.host.present?
  rescue URI::InvalidURIError
    errors.add(:base_url, "is not a valid URL")
  end

  def robots_policy_must_be_known
    errors.add(:configuration, "robots_policy must be one of #{ROBOTS_POLICIES.join(', ')}") unless ROBOTS_POLICIES.include?(robots_policy)
  end
end
