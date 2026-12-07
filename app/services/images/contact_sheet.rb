module Images
  # Several gallery images on one numbered sheet, so that a model can look at
  # a whole gallery in a few requests instead of one request per image.
  #
  # Up to nine tiles, three to a row, in the order given. Each tile shows its
  # image completely (padded, never cropped) inside a thin frame and carries
  # its number in the top left corner. The numbers are drawn as pixel digits
  # from rectangles: no font has to be installed, and the sheet looks the
  # same on every machine.
  #
  # A sheet is for the model only. A shop never receives one.
  class ContactSheet
    # Part of every sheet's identity: change it when the look of a sheet changes.
    LAYOUT = "sheet-v1".freeze
    COLUMNS = 3
    MAX_TILES = 9
    TILE = 512
    FRAME = 4
    FRAME_COLOUR = [ 64, 64, 64 ].freeze
    WHITE = [ 255, 255, 255 ].freeze
    BLACK = [ 0, 0, 0 ].freeze

    Tile = Data.define(:path, :number, :sha256)
    Sheet = Data.define(:path, :width, :height, :numbers, :identity)

    # Digits as 5 x 7 pixels.
    GLYPHS = {
      "0" => %w[01110 10001 10011 10101 11001 10001 01110], "1" => %w[00100 01100 00100 00100 00100 00100 01110],
      "2" => %w[01110 10001 00001 00010 00100 01000 11111], "3" => %w[11110 00001 00001 01110 00001 00001 11110],
      "4" => %w[00010 00110 01010 10010 11111 00010 00010], "5" => %w[11111 10000 11110 00001 00001 10001 01110],
      "6" => %w[00110 01000 10000 11110 10001 10001 01110], "7" => %w[11111 00001 00010 00100 01000 01000 01000],
      "8" => %w[01110 10001 10001 01110 10001 10001 01110], "9" => %w[01110 10001 10001 01111 00001 00010 01100]
    }.freeze
    PIXEL = 6
    GLYPH_WIDTH = 5 * PIXEL
    GLYPH_HEIGHT = 7 * PIXEL
    LABEL_PADDING = 8
    LABEL_GAP = 6
    LABEL_OUTLINE = 2

    def self.identity(tiles, tile_size: TILE)
      "#{LAYOUT}:#{tile_size}:#{COLUMNS}:#{tiles.map { |tile| "#{tile.number}=#{tile.sha256}" }.join(',')}"
    end

    def initialize(processor: Processor.new, tile_size: TILE)
      @processor = processor
      @tile_size = tile_size
    end

    def build(tiles, output:)
      raise ArgumentError, "a contact sheet holds 1 to #{MAX_TILES} images, not #{tiles.size}" unless (1..MAX_TILES).cover?(tiles.size)

      vips = Processor.vips
      begin
        images = tiles.map { |tile| tile_image(tile) }
        # A last row that is not full is filled with white.
        sheet = images.size == 1 ? images.first : vips::Image.arrayjoin(images, across: [ images.size, COLUMNS ].min, background: WHITE)
        @processor.write_jpeg(sheet, output)
      rescue vips::Error => e
        raise ProcessingError, "libvips could not build the contact sheet: #{e.message.lines.first.to_s.strip.truncate(300)}"
      end

      Sheet.new(path: output, width: sheet.width, height: sheet.height, numbers: tiles.map(&:number), identity: self.class.identity(tiles, tile_size: @tile_size))
    end

    # The rectangles of a number's label as [left, top, right, bottom],
    # relative to the tile: outline, box, digit pixels.
    def label(number)
      digits = number.to_s.chars
      box_width = (2 * LABEL_PADDING) + (digits.size * GLYPH_WIDTH) + ((digits.size - 1) * LABEL_GAP)
      box_height = (2 * LABEL_PADDING) + GLYPH_HEIGHT
      origin = FRAME + LABEL_OUTLINE

      pixels = digits.each_with_index.flat_map do |digit, position|
        glyph_rectangles(digit, origin + LABEL_PADDING + (position * (GLYPH_WIDTH + LABEL_GAP)), origin + LABEL_PADDING)
      end
      {
        outline: [ [ FRAME, FRAME, origin + box_width + LABEL_OUTLINE - 1, origin + box_height + LABEL_OUTLINE - 1 ] ],
        box: [ [ origin, origin, origin + box_width - 1, origin + box_height - 1 ] ],
        digits: pixels
      }
    end

    private

    # The image scaled into the tile, centred on white, framed and numbered.
    def tile_image(tile)
      inner = @tile_size - (2 * FRAME)
      image = @processor.load(tile.path, box: inner, enlarge: true)
      image = image.gravity(:centre, inner, inner, extend: :background, background: WHITE)
      image = image.embed(FRAME, FRAME, @tile_size, @tile_size, extend: :background, background: FRAME_COLOUR)

      label = label(tile.number)
      image.mutate do |canvas|
        { outline: WHITE, box: BLACK, digits: WHITE }.each do |layer, colour|
          label[layer].each { |left, top, right, bottom| canvas.draw_rect!(colour, left, top, right - left + 1, bottom - top + 1, fill: true) }
        end
      end
    end

    # One rectangle per run of set pixels in a row.
    def glyph_rectangles(digit, left, top)
      GLYPHS.fetch(digit).each_with_index.flat_map do |row, line|
        row.enum_for(:scan, /1+/).map do
          match = Regexp.last_match
          [
            left + (match.begin(0) * PIXEL), top + (line * PIXEL),
            left + (match.end(0) * PIXEL) - 1, top + ((line + 1) * PIXEL) - 1
          ]
        end
      end
    end
  end
end
