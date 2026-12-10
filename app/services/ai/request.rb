module Ai
  # One question to a model: instructions, the material (texts and images) and
  # the JSON schema the answer must follow.
  #
  # The fingerprint covers everything that can change the answer. A request
  # with a fingerprint that was answered before is answered from the cache
  # (Ai::Client), so a new prompt version, rule version, model or reasoning
  # setting asks again and nothing else does.
  Request = Data.define(
    :provider, :model, :purpose, :prompt_version, :rules_version, :instructions, :parts,
    :schema_name, :schema, :reasoning_effort, :max_output_tokens
  ) do
    def initialize(model:, purpose:, prompt_version:, instructions:, parts:, schema_name:, schema:, max_output_tokens:,
                   provider: Ai::PROVIDER, rules_version: nil, reasoning_effort: FeedSettings.ai_reasoning_effort)
      super
    end

    def fingerprint
      Digest::SHA256.hexdigest(JSON.generate(fingerprint_source))
    end

    def texts = parts.grep(Ai::TextPart)
    def images = parts.grep(Ai::ImagePart)

    private

    def fingerprint_source
      {
        "provider" => provider, "model" => model, "purpose" => purpose,
        "prompt_version" => prompt_version, "rules_version" => rules_version,
        "reasoning_effort" => reasoning_effort, "max_output_tokens" => max_output_tokens,
        "instructions" => digest(instructions),
        "schema" => digest("#{schema_name}\n#{JSON.generate(schema)}"),
        "parts" => parts.map { |part| part_source(part) }
      }
    end

    def part_source(part)
      case part
      when Ai::TextPart then [ "text", digest(part.text) ]
      when Ai::ImagePart then [ "image", part.identity, part.detail ]
      else raise ArgumentError, "unknown request part #{part.class}"
      end
    end

    def digest(text) = Digest::SHA256.hexdigest(text.to_s)
  end
end
