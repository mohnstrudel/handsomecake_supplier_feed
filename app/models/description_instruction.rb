# A text of the instructions for product descriptions, as a person worded it
# on the admin page (owner, 2026-12-10; docs/AI.md, "The description
# prompt"). Rows are only ever added; the latest says which text the next
# description is written with:
#
#   saved     a wording a person saved
#   reused    an earlier wording used again (reused_from)
#   built_in  back to the text in the code; carries no wording
#
# Only the wording is stored. The frame, the schema and the rules stay in
# Ai::Prompts::ProductCopy and are sent with every text. Saving asks no
# model and writes no description again.
class DescriptionInstruction < ApplicationRecord
  ACTIONS = %w[saved reused built_in].freeze
  WORDING = (Ai::Prompts::ProductCopy::TEXTS + Ai::Prompts::ProductCopy::NUMBERS).map(&:to_s).freeze

  belongs_to :reused_from, class_name: "DescriptionInstruction", optional: true

  # Line breaks as a browser sends them become plain ones; control
  # characters and the space around the text go.
  normalizes(*Ai::Prompts::ProductCopy::TEXTS, with: ->(text) { text.to_s.gsub(/\r\n?/, "\n").gsub(/[^\P{Cc}\n\t]/, "").strip })

  validates :action, inclusion: { in: ACTIONS }
  validates :saved_by, presence: true
  validates :reused_from, presence: true, if: :reused?
  validate :wording_fits

  scope :recent, -> { order(id: :desc) }

  def self.latest = recent.first

  # The wording the next description is written with.
  def self.wording_in_use = latest&.wording || Ai::Prompts::ProductCopy::BUILT_IN

  def built_in? = action == "built_in"
  def reused? = action == "reused"

  def wording
    return Ai::Prompts::ProductCopy::BUILT_IN if built_in?

    Ai::Prompts::ProductCopy::Wording.new(**attributes.slice(*WORDING).symbolize_keys)
  end

  def version = wording.version

  # Written once, never changed or removed: the history says which text
  # wrote which description.
  def readonly? = persisted?

  private

  def wording_fits
    if built_in?
      errors.add(:base, "Going back to the built-in text carries no wording.") if attributes.slice(*WORDING).values.any?
    else
      checked = wording.with(**Ai::Prompts::ProductCopy::NUMBERS.index_with { |name| whole(name) })
      checked.problems.each { |problem| errors.add(:base, problem) }
    end
  end

  # A number as a person typed it: "70.5" or "seventy" is no number,
  # although an integer column would read 70 and 0 from them.
  def whole(name)
    typed = read_attribute_before_type_cast(name.to_s)
    typed.is_a?(String) && !typed.strip.match?(/\A\d+\z/) ? nil : public_send(name)
  end
end
