# A prepared value knows where it comes from, and a value a person set is
# locked: a later automatic run, a new analysis by a model included, leaves
# it alone until a person unlocks it.
#
#   prepared.prepare("model", character: "Gojo Satoru")   # skipped if locked
#   prepared.correct(character: "Satoru Gojo")            # sets and locks
#   prepared.unlock("character")
module PreparedFields
  extend ActiveSupport::Concern

  ORIGINS = %w[supplier derived model manual].freeze

  # Sets values on behalf of an automatic step and records their origin.
  # Returns the names of the fields that were left alone because a person
  # set them.
  def prepare(origin, attributes)
    origin = origin.to_s
    raise ArgumentError, "unknown origin #{origin}" unless ORIGINS.include?(origin) && origin != "manual"

    attributes = checked(attributes)
    skipped = attributes.keys & locked_fields
    attributes.except(*skipped).each { |name, value| write_prepared(name, value, origin) }
    skipped
  end

  # Sets values on behalf of a person and locks them.
  def correct(attributes)
    attributes = checked(attributes)
    attributes.each { |name, value| write_prepared(name, value, "manual") }
    self.locked_fields = (locked_fields + attributes.keys).uniq
    attributes.keys
  end

  # Hands fields back to the automatic preparation. Their values stay until
  # the step that owns them runs again.
  def unlock(*names)
    self.locked_fields = locked_fields - names.flatten.map(&:to_s)
  end

  def locked?(name) = locked_fields.include?(name.to_s)
  def origin_of(name) = field_origins[name.to_s]

  private

  def checked(attributes)
    attributes = attributes.to_h.stringify_keys
    unknown = attributes.keys - self.class::PREPARED_FIELDS
    raise ArgumentError, "not a prepared field: #{unknown.join(', ')}" if unknown.any?

    attributes
  end

  def write_prepared(name, value, origin)
    public_send("#{name}=", value)
    self.field_origins = value.nil? ? field_origins.except(name) : field_origins.merge(name => origin)
  end
end
