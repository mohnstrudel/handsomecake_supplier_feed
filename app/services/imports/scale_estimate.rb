module Imports
  # A scale for a statue whose listing states none, from its height: a
  # character of 180 cm at a height of 40 cm is 1:4.5, so about 1:4. The
  # owner's rule; the result is an estimate and is marked as one wherever it
  # is stored. Base, pose and the character's real size make it rough.
  module ScaleEstimate
    REFERENCE_HEIGHT_CM = 180

    module_function

    # height_cm: a number of centimetres. scales: the "1:N" values to choose
    # from. nil when there is no height or the result would be far outside
    # the given scales.
    def call(height_cm, scales: FeedSettings.import_scales)
      height = decimal(height_cm)
      denominators = scales.filter_map { |scale| scale[/\A1:(\d+)\z/, 1]&.to_i }.select(&:positive?).sort
      return nil if height.nil? || !height.positive? || denominators.empty?

      ratio = REFERENCE_HEIGHT_CM / height
      return nil if ratio < denominators.first / BigDecimal(2) || ratio > denominators.last * BigDecimal("1.5")

      # Between two scales the larger statue wins.
      "1:#{denominators.min_by { |denominator| [ (denominator - ratio).abs, denominator ] }}"
    end

    def decimal(value)
      BigDecimal(value.to_s)
    rescue ArgumentError
      nil
    end
  end
end
