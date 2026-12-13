require "zlib"

# Image files for specs, written in plain Ruby so that no spec depends on an
# image tool to produce its input.
module ImageFixtures
  module_function

  # A PNG whose upper half has one colour and whose lower half another.
  # Colours with four values make an RGBA image, with one value a greyscale
  # image. depth: 8 or 16 bits per sample.
  def png(width, height, top: [ 200, 30, 30 ], bottom: top, depth: 8)
    colour_type = { 1 => 0, 3 => 2, 4 => 6 }.fetch(top.size)
    pack = depth == 16 ? "n*" : "C*"
    scale = depth == 16 ? 257 : 1
    rows = (0...height).map do |y|
      "\x00".b + ((y < height / 2.0 ? top : bottom).map { |value| value * scale }.pack(pack) * width)
    end
    signature = "\x89PNG\r\n\x1A\n".b
    signature + chunk("IHDR", [ width, height, depth, colour_type, 0, 0, 0 ].pack("NNC5")) + chunk("IDAT", Zlib::Deflate.deflate(rows.join)) + chunk("IEND", "".b)
  end

  def write_png(path, width, height, **options)
    File.binwrite(path, png(width, height, **options))
    path
  end

  # Directions in RGB that leave the brightness (Rec. 601 luma) as it is:
  # a picture in another hue, about as bright.
  HUES = {
    red: [ 0.701, -0.299, -0.299 ], blue: [ -0.114, -0.114, 0.886 ], green: [ -0.587, 0.413, -0.587 ], grey: [ 0.0, 0.0, 0.0 ]
  }.freeze

  # A picture with structure, for the visual fingerprint: a grid of blocks
  # (columns x rows), each with a brightness drawn from Random.new(seed),
  # in one hue. The same seed in another hue is the same picture in other
  # colours of about the same brightness; another seed is another picture.
  # The repository has no photo (owner, 2026-12-13): this stands in for one.
  def blocks(width, height, seed:, hue: :red, columns: 7, rows: 6, chroma: 60)
    random = Random.new(seed)
    levels = Array.new(rows) { Array.new(columns) { 70 + (random.rand(12) * 10) } }
    direction = HUES.fetch(hue)
    colours = levels.map { |row| row.map { |level| direction.map { |share| (level + (share * chroma)).round.clamp(0, 255) } } }
    lines = (0...height).map do |y|
      row = colours[y * rows / height]
      "\x00".b + (0...width).map { |x| row[x * columns / width] }.flatten.pack("C*")
    end
    signature = "\x89PNG\r\n\x1A\n".b
    signature + chunk("IHDR", [ width, height, 8, 2, 0, 0, 0 ].pack("NNC5")) + chunk("IDAT", Zlib::Deflate.deflate(lines.join)) + chunk("IEND", "".b)
  end

  def chunk(type, data)
    [ data.bytesize ].pack("N") + type.b + data + [ Zlib.crc32(type.b + data) ].pack("N")
  end
end
