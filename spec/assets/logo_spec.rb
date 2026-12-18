require "rails_helper"

# The logo (#77; docs/design/README.md): the app's own drawing, a slice of
# cake as pixel art, written as rectangles. It is no file of a supplier, no
# traced photo and no clip art, and it loads nothing: the spec holds what a
# file can show of that.
RSpec.describe "The logo", type: :request do
  let(:file) { Rails.root.join("app/assets/images/logo.svg") }
  let(:source) { file.read }
  let(:document) { Nokogiri::XML(source) { |config| config.strict.nonet } }
  let(:svg) { document.root }
  let(:rects) { document.xpath("//*[local-name()='rect']") }

  it "is well-formed, square and drawn with crisp edges" do
    expect { document }.not_to raise_error
    expect(svg.name).to eq("svg")
    expect(svg.namespace.href).to eq("http://www.w3.org/2000/svg")
    expect(svg["viewBox"]).to eq("0 0 20 20")
    expect(svg["shape-rendering"]).to eq("crispEdges")
    expect(document.xpath("//*[local-name()='title']").map(&:text)).to eq([ "HandsomeCake" ])
  end

  it "is made of rectangles and nothing else" do
    expect(document.xpath("//*").map(&:name).uniq).to contain_exactly("svg", "title", "g", "rect")
    expect(rects.flat_map { |rect| rect.attributes.keys }.uniq).to contain_exactly("x", "y", "width", "height", "fill")
    expect(source).not_to match(/<image|<use|<script|<style|<foreignObject|href|url\(|data:|<!DOCTYPE|<!ENTITY|javascript/i)
    expect(file.size).to be < 6.kilobytes
  end

  it "keeps every rectangle on the grid, one row high, in at most eight colours" do
    rects.each do |rect|
      x, y, width, height = %w[x y width height].map { |name| Integer(rect[name]) }

      expect(height).to eq(1)
      expect(x).to be_between(0, 19)
      expect(y).to be_between(0, 19)
      expect(x + width).to be <= 20
    end
    colours = rects.map { |rect| rect["fill"] }.uniq
    expect(colours).to all(match(/\A#\h{6}\z/))
    expect(colours.size).to be <= 8
  end

  # The comment of the file holds the drawing as rows of letters; the rectangles are written from it.
  it "draws exactly the grid its comment shows" do
    comment = document.xpath("//comment()").first.text
    rows = comment.lines.map(&:strip).grep(/\A[.A-Z]{20}\z/)
    key = comment.scan(/^\s*([A-Z]) (#\h{6})$/).to_h
    expect(rows.size).to eq(20)

    drawn = Array.new(20) { Array.new(20, ".") }
    rects.each do |rect|
      Integer(rect["width"]).times { |offset| drawn[Integer(rect["y"])][Integer(rect["x"]) + offset] = key.key(rect["fill"]) }
    end

    expect(drawn.map(&:join)).to eq(rows)
    expect(key.keys).to match_array(rows.join.chars.uniq - [ "." ])
  end

  it "is served by the app under its digested path" do
    logo = Rails.application.assets.load_path.find("logo.svg")

    get "/assets/#{logo.digested_path}"

    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq("image/svg+xml")
  end
end
