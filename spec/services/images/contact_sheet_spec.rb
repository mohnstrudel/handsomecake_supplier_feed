require "rails_helper"

RSpec.describe Images::ContactSheet do
  let(:dir) { Dir.mktmpdir("contact-sheet-spec-") }
  let(:output) { File.join(dir, "sheet.jpg") }

  after { FileUtils.remove_entry(dir) }

  COLOURS = [ [ 200, 30, 30 ], [ 30, 160, 60 ], [ 30, 60, 200 ], [ 220, 200, 40 ], [ 160, 40, 180 ], [ 40, 190, 200 ], [ 120, 120, 120 ], [ 240, 130, 30 ], [ 90, 50, 20 ] ].freeze

  def tile(number, sha256 = Digest::SHA256.hexdigest("file #{number}"), path: "/tmp/original-#{number}")
    described_class::Tile.new(path: path, number: number, sha256: sha256)
  end

  # Tiles numbered from `first`, each a plain image of its own colour.
  def tiles(count, first: 1, width: 600, height: 600)
    Array.new(count) do |index|
      path = ImageFixtures.write_png(File.join(dir, "original-#{index}"), width, height, top: COLOURS[index])
      tile(first + index, path: path)
    end
  end

  def pixel(x, y) = Images::Processor.vips::Image.new_from_file(output).getpoint(x, y).map(&:round)

  def near?(actual, expected, tolerance = 8) = actual.zip(expected).all? { |a, b| (a - b).abs <= tolerance }

  describe ".identity" do
    it "names the files, their numbers and the layout, not the sheet's bytes" do
      identity = described_class.identity([ tile(1, "a" * 64), tile(2, "b" * 64) ])

      expect(identity).to eq("sheet-v1:512:3:1=#{'a' * 64},2=#{'b' * 64}")
    end

    it "changes with the files, their order and their numbers" do
      base = described_class.identity([ tile(1), tile(2) ])

      expect(described_class.identity([ tile(1), tile(3) ])).not_to eq(base)
      expect(described_class.identity([ tile(2), tile(1) ])).not_to eq(base)
      expect(described_class.identity([ tile(1), tile(2, Digest::SHA256.hexdigest("other")) ])).not_to eq(base)
    end
  end

  describe "#build" do
    subject(:sheet) { described_class.new }

    it "lays the images out three to a row, in the order given" do
      result = sheet.build(tiles(7, first: 10), output: output)

      expect(result).to have_attributes(path: output, width: 1_536, height: 1_536, numbers: (10..16).to_a)
      expect(result.identity).to start_with("sheet-v1:512:3:10=")
      expect(Images::Processor.new.info(output)).to have_attributes(format: :jpeg, width: 1_536, height: 1_536)
      7.times do |index|
        centre = [ ((index % 3) * 512) + 256, ((index / 3) * 512) + 256 ]
        expect(near?(pixel(*centre), COLOURS[index])).to be(true), "tile #{index + 1} is not where it belongs"
      end
    end

    it "leaves the cells of an unfinished row white" do
      sheet.build(tiles(7), output: output)

      expect(pixel(512 + 256, 1_024 + 256).min).to be >= 247
      expect(pixel(1_024 + 256, 1_024 + 256).min).to be >= 247
    end

    it "is only as large as its tiles need" do
      expect(sheet.build(tiles(1), output: output)).to have_attributes(width: 512, height: 512)
      expect(sheet.build(tiles(2), output: output)).to have_attributes(width: 1_024, height: 512)
      expect(sheet.build(tiles(4), output: output)).to have_attributes(width: 1_536, height: 1_024)
      expect(sheet.build(tiles(9), output: output)).to have_attributes(width: 1_536, height: 1_536)
    end

    it "shows every image completely: padded with white, never cropped" do
      sheet.build(tiles(2, width: 1_000, height: 250), output: output)

      # The picture is 504 x 126 in the middle of its tile; above and below it is white.
      expect(near?(pixel(256, 256), COLOURS[0])).to be(true)
      expect(near?(pixel(20, 256), COLOURS[0])).to be(true)
      expect(pixel(400, 120).min).to be >= 247
      expect(pixel(400, 400).min).to be >= 247
    end

    it "enlarges a small image to the size of its tile" do
      sheet.build(tiles(2, width: 60, height: 60), output: output)

      expect(near?(pixel(20, 300), COLOURS[0])).to be(true)
      expect(near?(pixel(490, 490), COLOURS[0])).to be(true)
    end

    it "frames every tile" do
      sheet.build(tiles(2), output: output)

      expect(near?(pixel(1, 256), [ 64, 64, 64 ], 12)).to be(true)
      expect(near?(pixel(512 + 1, 256), [ 64, 64, 64 ], 12)).to be(true)
    end

    it "writes each tile's number in white on black into its top left corner" do
      sheet.build(tiles(2, first: 47), output: output)

      [ [ 47, 0 ], [ 48, 512 ] ].each do |number, offset|
        label = sheet.label(number)
        left, top, right, bottom = label[:digits].first
        expect(pixel(offset + ((left + right) / 2), (top + bottom) / 2).min).to be >= 235
        box_left, box_top, = label[:box].sole
        expect(pixel(offset + box_left + 2, box_top + 2).max).to be <= 20
      end
    end

    it "takes one to nine images" do
      expect { sheet.build([], output: output) }.to raise_error(ArgumentError, /1 to 9 images, not 0/)
      expect { sheet.build(Array.new(10) { |index| tile(index + 1) }, output: output) }.to raise_error(ArgumentError, /not 10/)
    end

    # Nine originals open at once is what a run was killed for (#149).
    # libvips holds an interlaced PNG as a whole while it is open, and
    # counts that memory; the garbage collector stands still, so that an
    # original the code leaves open stays open.
    it "has closed every original when it is done: only the small tiles are left" do
      vips = Images::Processor.vips
      side = 1_500
      plain = ImageFixtures.write_png(File.join(dir, "plain.png"), side, side, top: COLOURS[0], bottom: COLOURS[1])
      path = File.join(dir, "interlaced.png")
      vips::Image.new_from_file(plain).pngsave(path, interlace: true)
      originals = Array.new(9) { |index| tile(index + 1, path: path) }

      GC.start
      GC.disable
      before = vips.tracked_mem
      sheet.build(originals, output: output)
      held = vips.tracked_mem - before

      one_tile = 512 * 512 * 3
      expect(held).to be < 9 * 4 * one_tile
      expect(9 * side * side * 3).to be > 2 * 9 * 4 * one_tile
    ensure
      GC.enable
    end

    it "reports an image it cannot read" do
      broken = File.join(dir, "broken")
      File.binwrite(broken, "\xFF\xD8\xFF\xE0".b + ("garbage " * 50))

      expect { sheet.build([ *tiles(1), tile(2, path: broken) ], output: output) }.to raise_error(Images::ProcessingError)
    end
  end

  describe "#label" do
    subject(:sheet) { described_class.new }

    # Paints the label's rectangles into a grid: "o" outline, "." box, "#" digit.
    def render(number)
      label = sheet.label(number)
      _, _, right, bottom = label[:outline].sole
      grid = Array.new(bottom + 1) { Array.new(right + 1, " ") }
      { outline: "o", box: ".", digits: "#" }.each do |layer, mark|
        label[layer].each { |x1, y1, x2, y2| (y1..y2).each { |y| (x1..x2).each { |x| grid[y][x] = mark } } }
      end
      grid
    end

    # The digit area sampled at the centre of every glyph pixel.
    def glyphs(number)
      grid = render(number)
      origin = described_class::FRAME + described_class::LABEL_OUTLINE + described_class::LABEL_PADDING
      step = described_class::GLYPH_WIDTH + described_class::LABEL_GAP
      number.to_s.size.times.map do |position|
        Array.new(7) do |row|
          Array.new(5) { |column| grid[origin + (row * 6) + 3][origin + (position * step) + (column * 6) + 3] == "#" ? "1" : "0" }.join
        end
      end
    end

    it "draws every digit as its 5 x 7 pixel glyph" do
      expect(glyphs(1234567890)).to eq("1234567890".chars.map { |digit| described_class::GLYPHS.fetch(digit) })
    end

    it "puts the digits in a box with an outline, inside the tile's frame" do
      grid = render(47)

      expect(grid[4][4]).to eq("o")
      expect(grid[6][6]).to eq(".")
      expect(grid.first(4).flatten.uniq).to eq([ " " ])
      expect(grid.size).to be < 80
      expect(grid.first.size).to be < 100
    end

    it "widens the box with the number of digits" do
      widths = [ 7, 47, 147 ].map { |number| sheet.label(number)[:box].sole[2] }

      expect(widths.uniq.sort).to eq(widths)
    end
  end
end
