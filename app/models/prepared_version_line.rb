# What one label of a product's variants stands for, as the description
# says it: "A: Kim Dokja" (owner, 2026-12-23, #117; docs/IMPORT.md, "What
# the letters stand for"). One row per prepared product and label, apart
# from the description a person edits: the step "version_lines" writes the
# text from the supplier's words, a person's text is locked, line by line.
#
# A row whose label no active variant holds is kept and not shown
# (Imports::VersionLines.shown, the one reader of what the shop gets).
class PreparedVersionLine < ApplicationRecord
  include PreparedFields

  PREPARED_FIELDS = %w[text].freeze
  # Where code took the text from: the option value's own words, a labelled
  # line of the supplier's description, or the letters of a set ("A and
  # B"). photos: the model's phrase of a later pull request (#117, PR 2);
  # nothing writes it yet. Empty for a line only a person wrote.
  SOURCES = %w[option description photos letters].freeze
  # A line is short: a longer text of the supplier is not used, and the
  # form refuses a longer one.
  LIMIT = 80
  LABEL_LIMIT = 40

  belongs_to :prepared_product, inverse_of: :version_lines

  validates :label, presence: true, length: { maximum: LABEL_LIMIT }, uniqueness: { scope: :prepared_product_id }
  validates :text, length: { maximum: LIMIT }, allow_nil: true
  validates :source, inclusion: { in: SOURCES }, allow_nil: true

  def text=(value)
    super(value.to_s.squish.presence)
  end
end
