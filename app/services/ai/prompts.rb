module Ai
  # One module per question a model is asked: the instructions, the JSON
  # schema of the answer and a VERSION. Change the version with every change
  # of instructions or schema; it is part of the cache key and stored with
  # every request, so answers can always be traced to the prompt that gave
  # them.
  #
  # Supplier texts and images are placed in the user message as data. The
  # instructions say so, and nothing in an answer is ever executed: code
  # reads the fields the schema defines.
  module Prompts
    # Wraps supplier-provided values for a prompt. The closing tag cannot be
    # forged from inside: angle brackets in the values are replaced.
    def self.data_block(tag, fields)
      lines = fields.filter_map do |label, value|
        text = Array(value).map { |item| item.to_s.strip }.reject(&:empty?).join("; ")
        "#{label}: #{text.tr('<>', '‹›')}" unless text.empty?
      end
      "<#{tag}>\n#{lines.join("\n")}\n</#{tag}>"
    end

    def self.object(properties)
      { "type" => "object", "additionalProperties" => false, "required" => properties.keys, "properties" => properties }
    end

    def self.string = { "type" => "string" }
    def self.nullable_string = { "type" => %w[string null] }
    def self.nullable_integer = { "type" => %w[integer null] }
    def self.enum(values) = { "type" => "string", "enum" => values }
    def self.array(items) = { "type" => "array", "items" => items }
  end
end
