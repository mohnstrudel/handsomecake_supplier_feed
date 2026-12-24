# Units the owner bought for a variant of the shop (docs/SHOPIFY.md,
# "Stock"). Until StoreMate is connected a person keeps these up: in the
# admin interface or from a file (bin/rails stock:purchases), always through
# Imports::Decisions. A take-over records the units the person said the
# owner has (source take_over).
#
# What counts (ShopVariant#purchased): for a variant the import created,
# every purchase; for one that was taken over, the units of the take-over
# and every other purchase from the day after it on
# (shop_variants.purchases_count_from). One dated before a take-over is
# kept and not counted: the units it brought are in the number a person
# stated when taking the stock over.
#
# Never deleted and never changed, except that it can be voided once.
class Purchase < ApplicationRecord
  SOURCES = %w[manual file take_over].freeze

  belongs_to :shop_variant, inverse_of: :purchases

  validates :quantity, numericality: { only_integer: true, greater_than: 0 }
  validates :purchased_on, :entered_by, presence: true
  validates :source, inclusion: { in: SOURCES }
  validate :only_voided, on: :update

  scope :standing, -> { where(voided_at: nil) }
  # What counts, as said above: the one rule, for a variant
  # (ShopVariant#purchased) and for many at once (ShopVariant.ledger).
  scope :counting, lambda {
    standing.joins(:shop_variant).where.not(shop_variants: { managed_since: nil }).where(
      "shop_variants.basis = 'created' OR purchases.source = 'take_over' " \
      "OR shop_variants.purchases_count_from IS NULL OR purchases.purchased_on >= shop_variants.purchases_count_from"
    )
  }

  def voided? = voided_at.present?
  def readonly? = persisted? && voided_at_in_database.present?
  def destroy = raise(ActiveRecord::ReadOnlyRecord, "A purchase is voided, never deleted.")
  def delete = destroy

  def void!(by:, now: Time.current)
    raise ActiveRecord::ReadOnlyRecord, "The purchase is voided already." if voided?

    update!(voided_at: now, voided_by: by)
  end

  private

  def only_voided
    changed = changed_attribute_names_to_save - %w[voided_at voided_by updated_at]
    errors.add(:base, "A purchase is not changed, only voided.") if changed.any?
  end
end
