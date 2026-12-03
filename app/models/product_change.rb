class ProductChange < ApplicationRecord
  TYPES = %w[
    created price_change release_date_change availability_change variant_added variant_removed
    gallery_change attribute_change source_url_change delisted relisted
  ].freeze

  belongs_to :product, inverse_of: :changes_log
  belongs_to :sync_run, optional: true

  validates :change_type, inclusion: { in: TYPES }
  validates :detected_at, presence: true

  before_validation { self.detected_at ||= Time.current }
end
