# A text of the instructions for product descriptions, as a person worded it
# on the admin page (owner, 2026-12-10; docs/AI.md, "The description
# prompt"). Rows are only ever added; the latest says which text the next
# description is written with:
#
#   saved     a wording a person saved
#   reused    an earlier wording used again (reused_from)
#   built_in  back to the text in the code; carries no wording
#
# Only the wording is stored, and with it the model that writes the
# description and its translations (none: as configured, AI_CONTENT_MODEL).
# The frame and the schema stay in Ai::Prompts::ProductCopy and are sent
# with every text. A row saved before a part of the wording existed has no
# value for it and reads as the built-in value. Saving asks no model and
# writes no description again.
class DescriptionInstruction < ApplicationRecord
  ACTIONS = %w[saved reused built_in].freeze
  PROMPT = Ai::Prompts::ProductCopy
  WORDING = PROMPT::Wording.members.map(&:to_s).freeze

  # What the next description and its translations are written with, read
  # from one row: its wording, and its model or the configured one.
  InUse = Data.define(:wording, :model, :row)

  belongs_to :reused_from, class_name: "DescriptionInstruction", optional: true

  # Line breaks as a browser sends them become plain ones; control
  # characters and the space around the text go. Of the rules, a rule to a
  # line remains (Ai::Prompts::ProductCopy.rule_list).
  CLEAN = ->(text) { text.to_s.gsub(/\r\n?/, "\n").gsub(/[^\P{Cc}\n\t]/, "") }
  normalizes(*PROMPT::TEXTS, with: ->(text) { CLEAN.call(text).strip })
  normalizes :rules, with: ->(text) { PROMPT.rule_list(CLEAN.call(text)).join("\n") }
  normalizes :model, with: ->(name) { name.to_s.strip.presence }

  validates :action, inclusion: { in: ACTIONS }
  validates :saved_by, presence: true
  validates :reused_from, presence: true, if: :reused?
  validate :wording_fits
  validate :model_priced

  scope :recent, -> { order(id: :desc) }

  def self.latest = recent.first

  def self.in_use
    row = latest
    InUse.new(wording: row&.wording || PROMPT::BUILT_IN, model: row&.model || FeedSettings.ai_content_model, row: row)
  end

  # The wording the next description is written with.
  def self.wording_in_use = in_use.wording

  # The model the next description and its translations are written with.
  def self.model_in_use = in_use.model

  def built_in? = action == "built_in"
  def reused? = action == "reused"

  def wording
    return PROMPT::BUILT_IN if built_in?

    values = attributes.slice(*WORDING).symbolize_keys
    PROMPT::LATER.each { |name| values[name] = PROMPT::BUILT_IN.public_send(name) if values[name].nil? }
    PROMPT::Wording.new(**values)
  end

  def version = wording.version

  # Written once, never changed or removed: the history says which text
  # wrote which description.
  def readonly? = persisted?

  private

  def wording_fits
    if built_in?
      errors.add(:base, "Going back to the built-in text carries no wording.") if attributes.slice(*WORDING).values.any? { |value| !value.nil? }
      errors.add(:base, "Going back to the built-in text carries no model: the model is then as configured.") unless model.nil?
    else
      checked = wording.with(**PROMPT::NUMBERS.index_with { |name| whole(name) })
      checked.problems.each { |problem| errors.add(:base, problem) }
    end
  end

  # A call needs a price (Ai::PriceList): only a model that has one for
  # today can be chosen.
  def model_priced
    return if model.nil? || built_in? || Ai::PriceList.price_for(Ai::PROVIDER, model)

    errors.add(:base, "The model: #{model.truncate(100)} has no price for today in config/ai_model_prices.yml. Choose one of the list.")
  end

  # A number as a person typed it: "70.5" or "seventy" is no number,
  # although an integer column would read 70 and 0 from them.
  def whole(name)
    typed = read_attribute_before_type_cast(name.to_s)
    typed.is_a?(String) && !typed.strip.match?(/\A\d+\z/) ? nil : public_send(name)
  end
end
