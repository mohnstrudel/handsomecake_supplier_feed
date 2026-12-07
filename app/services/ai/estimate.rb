module Ai
  # Token counts before a call, for the budget reservation and for the plan a
  # benchmark prints. Deliberately on the high side: a reservation must not
  # be smaller than the bill. What a call really used comes from the provider
  # (Ai::Usage) and replaces the estimate.
  module Estimate
    # English and German prose is nearer four characters per token; JSON and
    # names are denser.
    CHARS_PER_TOKEN = 3
    REQUEST_OVERHEAD = 60

    # Images are counted in 32 px patches. The multiplier is the one the
    # provider documents for the neighbouring model families; for the models
    # in the price list it is not stated, which is one of the things the
    # benchmark measures.
    PATCH = 32
    IMAGE_MULTIPLIER_TENTHS = 12
    LOW_DETAIL_SIDE = 512
    HIGH_DETAIL_PATCHES = 2_500
    MAX_PATCHES = 30_000

    module_function

    def input_tokens(request)
      text = [ request.instructions, JSON.generate(request.schema), *request.texts.map(&:text) ].sum { |value| text_tokens(value) }
      images = request.images.sum { |image| image_tokens(width: image.width, height: image.height, detail: image.detail) }
      REQUEST_OVERHEAD + text + images
    end

    def text_tokens(text) = (text.to_s.length + CHARS_PER_TOKEN - 1) / CHARS_PER_TOKEN

    def image_tokens(width:, height:, detail: "high")
      ((image_patches(width: width, height: height, detail: detail) * IMAGE_MULTIPLIER_TENTHS) + 9) / 10
    end

    def image_patches(width:, height:, detail: "high")
      width = [ width.to_i, 1 ].max
      height = [ height.to_i, 1 ].max

      case detail.to_s
      when "low"
        longest = [ width, height ].max
        width, height = [ width, height ].map { |side| (side * LOW_DETAIL_SIDE + longest - 1) / longest } if longest > LOW_DETAIL_SIDE
        patches(width, height)
      when "high" then [ patches(width, height), HIGH_DETAIL_PATCHES ].min
      else [ patches(width, height), MAX_PATCHES ].min
      end
    end

    def patches(width, height) = ((width + PATCH - 1) / PATCH) * ((height + PATCH - 1) / PATCH)
  end
end
