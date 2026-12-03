module Synchronization
  # Compares two ContentState structures and describes what changed in terms a
  # downstream consumer cares about: prices, release dates, availability,
  # variants coming and going, and gallery changes.
  class ChangeDetector
    Change = Data.define(:change_type, :field_name, :previous_value, :new_value)

    PRICE_FIELDS = %w[full_price deposit_price remaining_balance currency installment_plan].freeze
    RELEASE_FIELDS = %w[release_date release_date_raw].freeze
    TEXT_LIMIT = 2_000

    def initialize(before, after)
      @before = before
      @after = after
    end

    def changes
      @changes ||= attribute_changes + variant_changes + gallery_changes
    end

    def changed? = changes.any?

    private

    def attribute_changes
      before = @before.fetch("attributes", {})
      after = @after.fetch("attributes", {})
      changes = []

      if RELEASE_FIELDS.any? { |field| before[field] != after[field] }
        changes << Change.new("release_date_change", "release_date",
                              { "raw" => before["release_date_raw"], "date" => before["release_date"] },
                              { "raw" => after["release_date_raw"], "date" => after["release_date"] })
      end

      (ContentState::ATTRIBUTES - RELEASE_FIELDS).each do |field|
        next if before[field] == after[field]

        type = field == "availability" ? "availability_change" : "attribute_change"
        changes << Change.new(type, field, compact_value(before[field]), compact_value(after[field]))
      end
      changes
    end

    def variant_changes
      before = @before.fetch("variants", {})
      after = @after.fetch("variants", {})
      changes = []

      (after.keys - before.keys).each { |key| changes << Change.new("variant_added", "variants.#{key}", nil, after[key]) }
      (before.keys - after.keys).each { |key| changes << Change.new("variant_removed", "variants.#{key}", before[key], nil) }

      (before.keys & after.keys).each do |key|
        old, new = before[key], after[key]
        ContentState::VARIANT_ATTRIBUTES.each do |field|
          next if old[field] == new[field]

          type =
            if PRICE_FIELDS.include?(field) then "price_change"
            elsif field == "availability" then "availability_change"
            else "attribute_change"
            end
          changes << Change.new(type, "variants.#{key}.#{field}",
                                { "variant" => old["name"], "value" => old[field], "currency" => old["currency"] }.compact,
                                { "variant" => new["name"], "value" => new[field], "currency" => new["currency"] }.compact)
        end
      end
      changes
    end

    def gallery_changes
      before = @before.fetch("images", [])
      after = @after.fetch("images", [])
      return [] if before == after

      before_keys = before.map { |image| image["key"] }
      after_keys = after.map { |image| image["key"] }
      before_urls = before.to_h { |image| [ image["key"], image["url"] ] }
      summary = {
        "added" => after.reject { |image| before_keys.include?(image["key"]) }.map { |image| image["url"] },
        "removed" => before.reject { |image| after_keys.include?(image["key"]) }.map { |image| image["url"] },
        "reordered" => (before_keys & after_keys) != (after_keys & before_keys),
        "urls_changed" => after.count { |image| before_urls.key?(image["key"]) && before_urls[image["key"]] != image["url"] }
      }
      [ Change.new("gallery_change", "images", { "count" => before.size, "primary" => before.first&.dig("url") },
                   { "count" => after.size, "primary" => after.first&.dig("url") }.merge(summary)) ]
    end

    def compact_value(value)
      value.is_a?(String) && value.length > TEXT_LIMIT ? "#{value[0, TEXT_LIMIT]}…" : value
    end
  end
end
