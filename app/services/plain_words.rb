# What a person reads where the preparation or a push says that something is
# missing, unclear or in the way (#118; docs/IMPORT.md, "What a person
# reads"): from a code and the text that was stored with it, one plain
# sentence on what is missing and one on what to do.
#
# It works when a page is drawn, and nowhere else. The stored texts stay as
# they are, for three reasons: an accepted finding is recognised by its
# stored text (Imports::State.same?), code reads some of them
# (Shopify::PushAndActivate, Imports::Automation::MaintenanceCheck), and a
# record made before reads as plainly as a new one. So nothing here may be
# written to a table, become part of a step's input, or be compared.
#
# A stored text no pattern knows gives the general sentence of its code; the
# page shows the stored text folded away either way.
module PlainWords
  # says: what is missing or unclear, for which variant, in the words the
  # page shows. todo: the one thing to do about it, or nil.
  Sentence = Data.define(:says, :todo) do
    def initialize(says:, todo: nil) = super
    def to_s = [ says, todo ].compact.join(" ")
  end

  # What was stored under one code, as a person reads it. entries: the
  # stored entries behind it.
  Finding = Data.define(:code, :label, :sentences, :entries) do
    def says = sentences.map(&:says).join(" ")
    def details = entries.filter_map { |entry| entry["detail"].presence }
    def steps = entries.filter_map { |entry| entry["step"].presence }.uniq
  end

  # How many names a sentence spells out before it counts the rest.
  NAMED = 6

  # The words of the buttons and places of the product's page a sentence may
  # send to; spec/requests/admin/plain_sentences_spec.rb looks for each.
  VARIANTS = "\"Variants & pricing\"".freeze
  READ_ENTRIES = "\"Read the shop's entries again\"".freeze
  READ_SHOP = "\"Read the shop (dry run)\"".freeze
  READ_STOCK = "\"Check stock and prices (dry run)\"".freeze
  READ_DRAFT = "\"Check the draft for activation (dry run)\"".freeze
  FINISH = "\"Finish review\"".freeze
  PREPARE = "\"Prepare again\"".freeze
  # What a good dry run offers: the only thing on the page that changes the shop.
  WRITE_STOCK = "\"Write the stock and prices…\"".freeze
  WRITE_PRODUCT = "\"Push into the shop…\"".freeze
  WRITE_DRAFT = "\"Activate the draft…\"".freeze
  FETCH = "\"Re-fetch details\" on the tab \"Supplier data\"".freeze

  # The parts of the preparation (Imports::Pipeline::STEP_NAMES) in words.
  STEPS = {
    "eligibility" => "the first check", "variants" => "the supplier's variants", "variant_values" => "edition, colour and scale", "pricing" => "the prices",
    "image_review" => "the image check", "analysis" => "the AI's look at the product", "franchise" => "the franchise", "identity" => "title and SKU",
    "copy" => "the description", "version_lines" => "what the letters stand for", "translation" => "the translations", "image_order" => "the image order",
    "successor" => "the search for the same statue in the shop"
  }.freeze

  module_function

  def step(name) = STEPS.fetch(name.to_s) { name.to_s.tr("_", " ") }

  # How something gets into the shop: the dry run (read) only looks, and
  # what ends a wait is the write it then offers. Where pushes are switched
  # off there is no such button, and the page says so.
  def look_and_write(read, write)
    return "Press #{read}." unless FeedSettings.shopify_admin_push_enabled?

    "Press #{read}. If it finds something to write, press #{write} and confirm."
  end

  # The stock, the prices and the discounts.
  def write_stock = look_and_write(READ_STOCK, WRITE_STOCK)

  # Why a product is not ready, and what to do about it, as a sentence:
  # from the product as it is now, not from when it was noted.
  def not_ready(prepared) = Context.new(prepared: prepared).not_ready

  # "A", "B" and "C": names as the page shows them.
  def quoted(names)
    names = names.map(&:to_s).uniq
    shown = names.first(names.size > NAMED ? NAMED - 1 : NAMED).map { |name| "\"#{name}\"" }
    shown << "#{names.size - shown.size} more" if names.size > shown.size
    shown.to_sentence
  end

  # The sentences with each thing to do said once: [ [ what is missing, … ], what to do ].
  def by_todo(sentences) = sentences.group_by(&:todo).map { |todo, own| [ own.map(&:says).uniq, todo ] }
end
