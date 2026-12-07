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

  def chunk(type, data)
    [ data.bytesize ].pack("N") + type.b + data + [ Zlib.crc32(type.b + data) ].pack("N")
  end
end
