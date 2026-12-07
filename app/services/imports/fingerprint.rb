require "digest"

module Imports
  # A stable digest of a step's input. A step that succeeded for an input is
  # not run again while the digest stays the same; that is what keeps an
  # unchanged product from being worked on, and paid for, twice.
  module Fingerprint
    module_function

    def digest(value)
      Digest::SHA256.hexdigest(JSON.generate(canonical(value)))
    end

    # Independent of the order of hash keys and of how a decimal or a date
    # happens to be represented.
    def canonical(value)
      case value
      when Hash then value.map { |key, item| [ key.to_s, canonical(item) ] }.sort_by(&:first)
      when Array then value.map { |item| canonical(item) }
      when BigDecimal then value.to_s("F")
      when Date, Time, ActiveSupport::TimeWithZone then value.iso8601
      when Symbol then value.to_s
      else value
      end
    end
  end
end
