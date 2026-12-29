require "digest"

# What a model said of one product of the shop and one listing of the
# supplier's catalogue (#165; docs/AI.md, "The statue comparison"), with what
# it was asked about. Written by OlderProducts::AskModel alone, read through
# OlderProducts::ModelAnswers. Rows are only added.
#
# A row holds for its question alone (.digest_of): the two titles, the
# addresses of the pictures, the prompt, the content rules and the model.
# Where one of them is another now, it says nothing.
#
# result:
#   answered     same_statue, likelihood and differences are the model's
#   refused      the model declined
#   unusable     its answer was cut off or could not be read
#   held_back    the content review approved no picture of one side, so
#                nothing was asked
#   unavailable  no picture of one side can be used (gone, damaged, none):
#                nothing was asked
#
# shown_pictures: which of the product's pictures the model was shown, those
# the content review approved; the listing's one was shown wherever it answered.
class ModelComparison < ApplicationRecord
  RESULTS = %w[answered refused unusable held_back unavailable].freeze
  # From here on "the same statue" counts (owner, 2026-12-29, on #165).
  LIKELY = 90
  # Above this a "no" contradicts itself.
  UNLIKELY = 50

  belongs_to :model_comparison_run
  belongs_to :supplier

  validates :shopify_product_id, :external_id, :product_title, :card_title, :product_pictures, :card_picture, presence: true
  validates :result, inclusion: { in: RESULTS }

  def self.digest_of(*asked) = Digest::SHA256.hexdigest(JSON.generate([ *asked, Ai::Tasks::CompareStatue::MODEL, Ai::Prompts::StatueComparison::VERSION, Ai::ContentRules::VERSION ]))

  def readonly? = persisted?
  def answered? = result == "answered"

  # The same statue, sure of it, and no difference named.
  def same? = answered? && same_statue == "yes" && likelihood >= LIKELY && differences.empty?
  # Another statue. It makes no product "no longer listed": a person confirms it.
  def another? = answered? && same_statue == "no" && likelihood <= UNLIKELY
end
