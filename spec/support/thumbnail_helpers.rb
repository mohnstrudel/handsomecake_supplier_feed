# The picture of a product in the lists and on the dashboard (admin/shared/_thumbnail):
# one size everywhere (the class `thumb`, 60 x 80 px; owner, decision U), the data
# attributes of its preview (preview_controller.js), the same file for the preview,
# and the quiet placeholder where there is no picture.
module ThumbnailHelpers
  def css_classes(node) = node["class"].to_s.split

  # node holds the small picture of url and its preview, and nothing else of the kind.
  def expect_thumbnail(node, url)
    holder = node.at_css("[data-controller='preview']")
    expect(holder).to be_present, "no preview in #{node.to_html.squish.truncate(300)}"
    expect(css_classes(holder)).to eq(%w[thumb])
    expect(holder["data-action"].split).to contain_exactly("pointerenter->preview#enter", "pointerleave->preview#leave")
    expect(node.css("img").size).to eq(2)

    small = holder.at_css("img[data-preview-target='thumbnail']")
    large = holder.at_css("img[data-preview-target='image']")
    expect(css_classes(small)).to eq(%w[thumb-image])
    expect(css_classes(large)).to contain_exactly("thumb-preview", "hidden")
    expect(large["aria-hidden"]).to eq("true")
    [ small, large ].each do |image|
      expect(image.to_h).to include("src" => url, "alt" => "", "loading" => "lazy", "referrerpolicy" => "no-referrer")
      # The Content Security Policy refuses a style attribute; the preview is placed by script.
      expect(image["style"]).to be_nil
    end
  end

  # node holds the placeholder at the same size, and no picture.
  def expect_placeholder(node)
    expect(node.css("img")).to be_empty
    expect(node.at_css("[data-controller='preview']")).to be_nil
    expect(css_classes(node.at_css("span.thumb"))).to eq(%w[thumb thumb-empty])
  end
end

RSpec.configure { |config| config.include ThumbnailHelpers, type: :request }
