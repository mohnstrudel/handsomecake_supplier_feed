# What one label of a product's variants stands for, as the description
# says it: "A: Kim Dokja" (owner, 2026-12-23, #117; docs/IMPORT.md, "What
# the letters stand for"). One row per prepared product and label, apart
# from the description a person edits: the step "version_lines" writes the
# text from the supplier's words, or from the photos where they are silent; a person's text is locked, line by line.
#
# A line that is words and no name has its translations here too, written by
# the step "translation" with the description's (docs/IMPORT.md, "The
# languages of a line"): a prepared field per language, so that a person's
# German line is locked alone and the French one goes on. Each keeps the
# English line it is of: once that is another, it is another line's
# translation and not shown.
#
# A row whose label no active variant holds is kept and not shown
# (Imports::VersionLines.shown, the one reader of what the shop gets).
class PreparedVersionLine < ApplicationRecord
  include PreparedFields

  LANGUAGES = Ai::Prompts::Translation::LANGUAGES
  PREPARED_FIELDS = [ "text", *LANGUAGES.keys.map { |language| "translation_#{language}" } ].freeze
  # Where code took the text from: the option value's own words, a labelled
  # line of the supplier's description, the photos (a model's words that
  # passed every check of code; Ai::Tasks::DescribeVersions), or the letters
  # of a set ("A and B"). Empty for a line only a person wrote.
  SOURCES = %w[option description photos letters].freeze
  # A line is short: a longer text of the supplier is not used, and the
  # form refuses a longer one. In every language.
  LIMIT = Ai::Prompts::Translation::LINE_LIMIT
  LABEL_LIMIT = 40

  belongs_to :prepared_product, inverse_of: :version_lines

  validates :label, presence: true, length: { maximum: LABEL_LIMIT }, uniqueness: { scope: :prepared_product_id }
  validates :text, length: { maximum: LIMIT }, allow_nil: true
  validates :source, inclusion: { in: SOURCES }, allow_nil: true
  validate :translations_are_short

  def self.field_of(language) = "translation_#{language}"

  def text=(value)
    super(value.to_s.squish.presence)
  end

  # translation_de, translation_fr: { "text" => "mit LED", "of" => "with LED" } or nil.
  LANGUAGES.each_key do |language|
    define_method(field_of(language)) { translations.to_h[language] }
    define_method("#{field_of(language)}=") { |value| self.translations = translations.to_h.merge(language => value).compact.presence }
  end

  # A text in that language as the prepared field keeps it: with the
  # English line it is of. nil for an empty one.
  def translated(value)
    value = value.to_s.squish.presence
    { "text" => value, "of" => text } if value
  end

  # The line in that language, or nil: none written, or one that is of
  # another English line than there is now.
  def translation(language)
    entry = translations.to_h[language.to_s]
    entry["text"] if entry && text.present? && entry["of"] == text
  end

  # Whether the line has no words in that language, a person's word aside: a
  # person's text of an earlier English line, or their empty one, is theirs.
  def needs_translation?(language) = translation(language).nil? && !locked?(self.class.field_of(language))

  # A person's text in that language that is of another English line than
  # there is now: kept, noted and not sent.
  def translation_outdated?(language)
    entry = translations.to_h[language.to_s]
    entry.present? && text.present? && entry["of"] != text && locked?(self.class.field_of(language))
  end

  private

  def translations_are_short
    translations.to_h.each do |language, entry|
      errors.add(:translations, "#{language}: at most #{LIMIT} characters") if entry["text"].to_s.size > LIMIT
    end
  end
end
