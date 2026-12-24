# Stand-ins for the model API. No spec reaches api.openai.com: WebMock answers
# with bodies shaped like the Responses API.
module AiHelpers
  OPENAI_URL = "https://api.openai.com/v1/responses".freeze
  TEST_API_KEY = "sk-test-0000000000000000".freeze

  def seed_ai_prices
    Ai::PriceList.sync!
  end

  def openai_usage(input: 1_200, output: 300, cached: 0, cache_write: 0, reasoning: 0)
    {
      "input_tokens" => input, "input_tokens_details" => { "cached_tokens" => cached, "cache_write_tokens" => cache_write },
      "output_tokens" => output, "output_tokens_details" => { "reasoning_tokens" => reasoning }, "total_tokens" => input + output
    }
  end

  def openai_answer(output, usage: openai_usage, id: "resp_test_1")
    {
      "id" => id, "object" => "response", "status" => "completed", "model" => "gpt-6-luna",
      "output" => [
        { "type" => "reasoning", "id" => "rs_1", "summary" => [] },
        { "type" => "message", "role" => "assistant", "status" => "completed",
          "content" => [ { "type" => "output_text", "text" => JSON.generate(output), "annotations" => [] } ] }
      ],
      "usage" => usage
    }
  end

  def openai_refusal(text = "I can't help with that.", usage: openai_usage(output: 20))
    {
      "id" => "resp_test_refusal", "status" => "completed",
      "output" => [ { "type" => "message", "role" => "assistant", "content" => [ { "type" => "refusal", "refusal" => text } ] } ],
      "usage" => usage
    }
  end

  def openai_error(message: "Something is wrong.", type: "invalid_request_error", code: nil, param: nil)
    { "error" => { "message" => message, "type" => type, "param" => param, "code" => code } }
  end

  def openai_http(body, status: 200, headers: {})
    { status: status, body: JSON.generate(body), headers: { "Content-Type" => "application/json", "x-request-id" => "req_test_1" }.merge(headers) }
  end

  # Answers the calls in the given order and repeats the last answer.
  def stub_openai(*answers)
    queue = answers.dup
    stub_request(:post, OPENAI_URL).to_return do |request|
      openai_requests << JSON.parse(request.body)
      queue.size > 1 ? queue.shift : queue.first
    end
  end

  # Answers every call with what the block returns for the request body.
  def stub_openai_with
    stub_request(:post, OPENAI_URL).to_return do |request|
      body = JSON.parse(request.body)
      openai_requests << body
      yield body
    end
  end

  def openai_timeout = { should_timeout: true }

  def openai_text(body) = body.dig("input", 0, "content").select { |part| part["type"] == "input_text" }.map { |part| part["text"] }.join("\n")
  def openai_images(body) = body.dig("input", 0, "content").select { |part| part["type"] == "input_image" }
  def openai_schema(body) = body.dig("text", "format", "name")

  # The image numbers a content review request asks about.
  def review_numbers(body) = openai_text(body).split(/numbers in reading order:|number is/).last.scan(/\d+/).map(&:to_i)

  # verdicts: { 1 => "approved", 2 => [ "excluded", "exposed_genitals" ], 3 => [ "uncertain", "possible_minor", "a note" ] }
  def openai_review(verdicts)
    images = verdicts.map do |number, (verdict, reason, note)|
      { "number" => number, "verdict" => verdict, "reasons" => Array(reason), "note" => note }
    end
    openai_http(openai_answer({ "images" => images }))
  end

  SAMPLE_ANALYSIS = {
    "product_type" => "statue", "product_type_confidence" => "high", "franchise" => "Elden Ring", "franchise_confidence" => "high",
    "characters" => [ { "name" => "Messmer", "confidence" => "high" } ], "theme" => nil, "material_stated" => nil,
    "visual_summary" => "A tall figure with a spear stands on a rocky base.", "features" => [ "LED flame" ], "versions_seen" => nil, "concerns" => []
  }.freeze
  SAMPLE_COPY = { "heading" => "Messmer the Impaler", "paragraph" => Array.new(60, "word").join(" "), "features" => [ "LED flame" ] }.freeze
  # The same statue, sure of it, no difference: what clears every hurdle of
  # Imports::Successors::Verdict that is the model's.
  SAMPLE_COMPARISON = { "same_statue" => "yes", "likelihood" => 95, "differences" => [] }.freeze
  SAMPLE_TRANSLATION = {
    "de" => { "heading" => "Messmer der Pfähler", "paragraph" => "Eine hohe Figur.", "features" => [ "LED-Flamme" ] },
    "fr" => { "heading" => "Messmer l'Empaleur", "paragraph" => "Une haute figure.", "features" => [ "Flamme LED" ] }
  }.freeze

  # A model that does all the work of the import layer without complaint.
  # overrides: schema name => response for that kind of request, or a lambda
  # that returns one (it is given the request body if it takes an argument).
  def stub_openai_pipeline(overrides = {})
    stub_openai_with do |body|
      schema = openai_schema(body)
      if overrides.key?(schema)
        override = overrides[schema]
        next override unless override.respond_to?(:call)
        next override.arity.zero? ? override.call : override.call(body)
      end

      case schema
      when "content_review" then openai_approve_all(body)
      when "product_analysis" then openai_http(openai_answer(SAMPLE_ANALYSIS))
      when "franchise_resolution" then openai_http(openai_answer({ "match" => nil, "short_name" => "Elden Ring", "confidence" => "high" }))
      when "product_copy" then openai_http(openai_answer(SAMPLE_COPY))
      when "translation" then openai_translation(body)
      when "listing_comparison" then openai_http(openai_answer(SAMPLE_COMPARISON))
      when "variant_options" then openai_variant_options(body)
      when "version_lines" then openai_version_lines(body)
      when "image_framing" then openai_framing(body)
      end
    end
  end

  # The lines a translation request carries (#117), in their order; and with
  # the labels they have there, [[label, line], …].
  def translation_labels(body) = openai_text(body).scan(/^Line (\S+): (.+)$/)
  def translation_lines(body) = translation_labels(body).map(&:last)

  # The sample translation, and with it each line asked about: as lines has
  # it ({ "with LED" => { "de" => "mit LED", "fr" => "avec LED" } }), else as
  # it is written, which is what a model answers for a name; with the
  # language behind it where the line has a word only English has.
  def openai_translation(body, lines = {})
    asked = translation_labels(body)
    answer = SAMPLE_TRANSLATION.to_h { |language, text| [ language, asked.any? ? text.merge("lines" => asked.map { |label, line| { "label" => label, "text" => lines.dig(line, language) || own_line(line, language) } }) : text ] }
    openai_http(openai_answer(answer))
  end

  def own_line(line, language) = line.match?(Ai::Tasks::Translate::ENGLISH) ? "#{line} (#{language})" : line

  # The values a variant options request asks about: { [option, value] => text }.
  def variant_values_asked(body)
    openai_text(body).scan(/^Value (\d+)\.(\d+): (.+)$/).to_h { |option, value, text| [ [ option.to_i, value.to_i ], text ] }
  end

  # The lines of the supplier's description a variant options request
  # carries: { number => text }.
  def variant_description_lines(body) = openai_text(body)[%r{<description>\n(.*?)\n</description>}m, 1].to_s.scan(/^Line (\d+): (.*)$/).to_h { |number, text| [ number.to_i, text ] }

  # The options whose versions a variant options request asks to compare.
  def variant_options_compared(body) = openai_text(body).scan(/^Compare the versions of option (\d+)\.$/).flatten.map(&:to_i)

  # What a version is described as where a spec says nothing of it: in the
  # first photo, named there, a plain base and nothing more, sure of it, and
  # no entry of the shop for it. So the versions of an option are level by
  # default, and nothing names them.
  PLAIN_VERSION = {
    "photos" => [ 1 ], "lines" => [], "identified_by" => "label", "base" => "plain", "backdrop" => "no", "extra_figures" => "no", "extra_parts" => "no",
    "lighting" => "no", "exceeds" => [], "colour_only" => "no", "colour" => nil, "edition" => nil, "certainty" => "high"
  }.freeze

  # Answers a variant options request: every asked value with what the
  # block, or readings, give it ({ text => { "edition" => …, "colour" => …,
  # "combines" => […], "certainty" => … } }), else no edition and no
  # colour, sure of it; and every value of an option it asks to compare
  # with what versions give it ({ text => { "base" => "scenic", … } }), else
  # PLAIN_VERSION.
  def openai_variant_options(body, readings = {}, versions = {})
    asked = variant_values_asked(body)
    values = asked.map do |(option, value), text|
      reading = readings.fetch(text, {})
      { "option" => option, "value" => value, "edition" => nil, "colour" => nil, "combines" => [], "certainty" => "high" }.merge(reading.stringify_keys)
    end
    compared = variant_options_compared(body)
    described = asked.select { |(option, _value), _text| compared.include?(option) }.map do |(option, value), text|
      { "option" => option, "value" => value }.merge(PLAIN_VERSION).merge(versions.fetch(text, {}).stringify_keys)
    end
    openai_http(openai_answer({ "values" => values, "versions" => described }))
  end

  # The versions a question about the photos of lettered versions names: { number => the supplier's value }.
  def versions_asked(body) = openai_text(body).scan(/^Version (\d+): (.+)$/).to_h { |number, value| [ number.to_i, value ] }

  # Answers a question about the photos of lettered versions (#117): every
  # version with what said gives it ({ "A" => { "sets_apart" => "red dress", … } }
  # or { "A" => "red dress" }), known by a label in the first photo and sure
  # of it. Without said the model cannot tell which version is which, so
  # that no line is written.
  def openai_version_lines(body, said = {}, same_contents: "yes")
    versions = versions_asked(body).map do |number, value|
      given = said[value]
      given = { "sets_apart" => given } if given.is_a?(String)
      known = given ? { "photos" => [ 1 ], "identified_by" => "label", "certainty" => "high" } : { "photos" => [], "identified_by" => "unclear", "certainty" => "low" }
      { "version" => number, "lines" => [], "sets_apart" => nil }.merge(known, given.to_h)
    end
    openai_http(openai_answer({ "same_contents" => same_contents, "versions" => versions }))
  end

  # The photo numbers an image framing request shows, across its sheets.
  def framing_numbers(body) = openai_text(body).scan(/^Sheet \d+: photos ([\d, ]+)\.$/).flatten.flat_map { |list| list.split(", ").map(&:to_i) }

  # What a photo is described as where a spec says nothing of it: the whole
  # statue from the front, centred and large, sure of it. So the supplier's
  # first photo stays first and the next one follows it.
  FRAMED = {
    "kind" => "statue", "framing" => "whole", "position" => "centre", "fill" => "large", "detail" => "none", "view" => "front",
    "closer_view_of" => nil, "confidence" => "high"
  }.freeze

  # Answers an image framing request: every photo it shows with what
  # described gives it ({ number => { "framing" => "detail", … } }), else FRAMED.
  def openai_framing(body, described = {})
    photos = framing_numbers(body).map { |number| FRAMED.merge("number" => number).merge(described.fetch(number, {}).stringify_keys) }
    openai_http(openai_answer({ "photos" => photos }))
  end

  # Images::Workspace for a benchmark or a rake task, without downloads.
  def fake_workspaces
    opened = []
    factory = Object.new
    factory.define_singleton_method(:open) do |_supplier, &block|
      workspace = FakeWorkspace.new
      opened << workspace
      block.call(workspace)
    end
    factory.define_singleton_method(:opened) { opened }
    factory
  end

  # Approves every image a content review request asks about.
  def openai_approve_all(body) = openai_review(review_numbers(body).index_with { "approved" })

  # The JSON bodies the application sent, in order.
  def openai_requests = (@openai_requests ||= [])

  def with_env(values)
    values.each { |key, value| ENV[key] = value }
    yield
  ensure
    values.each_key { |key| ENV.delete(key) }
  end

  def ai_request(text: "What is shown?", model: "gpt-6-luna", **overrides)
    Ai::Request.new(**{
      model: model, purpose: "test_question", prompt_version: "test-1", instructions: "Answer in JSON.",
      parts: [ Ai::TextPart.new(text: text) ], schema_name: "answer",
      schema: { "type" => "object", "additionalProperties" => false, "required" => [ "answer" ], "properties" => { "answer" => { "type" => "string" } } },
      reasoning_effort: "low", max_output_tokens: 1_000
    }.merge(overrides))
  end
end
