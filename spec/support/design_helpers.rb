# The stylesheet's sources as specs read them (docs/design/README.md): the
# tokens of app/assets/tailwind/tokens.css by name, and the contrast of two
# colours as WCAG 2 computes it.
module DesignHelpers
  STYLES = Rails.root.join("app/assets/tailwind")

  # The components, one file per area, in the order application.css imports them.
  COMPONENTS = %w[base frame dashboard lists product rest].map { |area| "components/#{area}.css" }.freeze

  def stylesheet_source(name) = STYLES.join(name).read

  # Without its comments, so that a sentence about a colour is no colour.
  def stylesheet_code(name) = stylesheet_source(name).gsub(%r{/\*.*?\*/}m, "")

  def components_code = COMPONENTS.map { |name| stylesheet_code(name) }.join("\n")

  # { "--color-ink" => "#22243A", … }: every custom property tokens.css defines.
  def design_tokens
    @design_tokens ||= stylesheet_code("tokens.css").scan(/(--[a-z0-9-]+):\s*([^;]+);/).to_h { |name, value| [ name, value.strip ] }
  end

  def token(name) = design_tokens.fetch("--color-#{name}")

  def luminance(hex)
    red, green, blue = hex.delete_prefix("#").scan(/../).map do |pair|
      channel = pair.to_i(16) / 255.0
      channel <= 0.04045 ? channel / 12.92 : ((channel + 0.055) / 1.055)**2.4
    end
    0.2126 * red + 0.7152 * green + 0.0722 * blue
  end

  def contrast(one, other)
    lighter, darker = [ luminance(one), luminance(other) ].sort.reverse
    (lighter + 0.05) / (darker + 0.05)
  end
end

RSpec.configure { |config| config.include DesignHelpers }
