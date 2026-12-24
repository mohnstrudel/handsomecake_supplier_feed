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

  # The grounds a person chooses among (AdminUser::GROUNDS); Cream is the one of @theme itself.
  GROUNDS = %w[cream sage mist].freeze

  # A block of tokens.css as { "--color-ink" => "#1E1A14", … }, by how it begins.
  def token_block(head)
    stylesheet_code("tokens.css")[/#{Regexp.escape(head)}\s*\{([^}]*)\}/, 1].scan(/(--[a-z0-9-]+):\s*([^;]+);/).to_h { |name, value| [ name, value.strip ] }
  end

  # Every token, with the colours of Cream; then what Sage or Mist sets again; and the bridge for `zinc`.
  def design_tokens = @design_tokens ||= token_block("@theme static")
  def ground_tokens(ground) = token_block(%(body[data-ground="#{ground}"]))
  def zinc_bridge = @zinc_bridge ||= token_block("@theme inline")

  # A colour as it is on a ground.
  def token(name, ground = "cream")
    @grounds ||= GROUNDS.to_h { |own| [ own, own == "cream" ? design_tokens : design_tokens.merge(ground_tokens(own)) ] }
    @grounds.fetch(ground).fetch("--color-#{name}")
  end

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
