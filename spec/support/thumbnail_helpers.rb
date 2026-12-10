# The small product image of the admin overview pages (admin/shared/_thumbnail):
# one size everywhere, the data attributes of its preview (preview_controller.js),
# the same file for the preview, and the placeholder where there is no image.
module ThumbnailHelpers
  SIZE = %w[h-16 w-12].freeze

  def css_classes(node) = node["class"].to_s.split

  # node holds the small image of url and its preview, and nothing else of the kind.
  def expect_thumbnail(node, url)
    holder = node.at_css("[data-controller='preview']")
    expect(holder).to be_present, "no preview in #{node.to_html.squish.truncate(300)}"
    expect(css_classes(holder)).to include(*SIZE, "flex-none")
    expect(holder["data-action"].split).to contain_exactly("pointerenter->preview#enter", "pointerleave->preview#leave")
    expect(node.css("img").size).to eq(2)

    small = holder.at_css("img[data-preview-target='thumbnail']")
    large = holder.at_css("img[data-preview-target='image']")
    expect(css_classes(small)).to include(*SIZE)
    expect(css_classes(large)).to include("fixed", "hidden", "h-80", "w-60", "pointer-events-none")
    expect(large["aria-hidden"]).to eq("true")
    [ small, large ].each do |image|
      expect(image.to_h).to include("src" => url, "alt" => "", "loading" => "lazy", "referrerpolicy" => "no-referrer")
      # The Content Security Policy refuses a style attribute; the preview is placed by script.
      expect(image["style"]).to be_nil
    end
  end

  # node holds the grey placeholder at the same size, and no image.
  def expect_placeholder(node)
    expect(node.css("img")).to be_empty
    expect(node.at_css("[data-controller='preview']")).to be_nil
    expect(css_classes(node.at_css("span.h-16.w-12"))).to include(*SIZE, "flex-none", "bg-zinc-100")
  end
end

RSpec.configure { |config| config.include ThumbnailHelpers, type: :request }
