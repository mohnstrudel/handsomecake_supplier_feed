require "tmpdir"

module Images
  # Reads and rewrites image files with libvips (gem ruby-vips). The library
  # is loaded when the first image is processed, so the application starts
  # without it; `Images::Processor.problem` says whether it is usable.
  #
  # The files come from a supplier's CDN and are not trusted:
  # * the format is read from the file's first bytes, and only JPEG, PNG,
  #   GIF, WebP and AVIF go any further;
  # * libvips is told to refuse its loaders for other, riskier formats
  #   (documents, vector graphics, anything read through ImageMagick);
  # * an image with more pixels than MAX_PIXELS is refused before its pixels
  #   are read;
  # * only the first frame of an animation is read;
  # * a damaged or truncated file is an error, not a half-read picture.
  #
  # What an original costs in memory depends on how it was saved. A baseline
  # JPEG and an ordinary PNG are read in strips and scaled while they are
  # read: a few megabytes. A progressive JPEG, an interlaced PNG, a WebP, a
  # GIF and an AVIF are held as a whole (docs/AI.md, "Image processing").
  # libvips gives that memory back when the picture is closed, and ruby-vips
  # closes it when the garbage collector finds the Ruby object, which knows
  # nothing of the memory behind it and may come many pictures later. So an
  # original is opened in two places (#header, #thumbnail) and closed there
  # before anything else happens: one at a time is open, and what #load
  # returns is the small picture in memory (#149).
  class Processor
    Info = Data.define(:format, :width, :height)

    SIGNATURES = {
      jpeg: ->(head) { head.start_with?("\xFF\xD8\xFF".b) },
      png: ->(head) { head.start_with?("\x89PNG\r\n\x1A\n".b) },
      gif: ->(head) { head.start_with?("GIF87a".b, "GIF89a".b) },
      webp: ->(head) { head[0, 4] == "RIFF".b && head[8, 4] == "WEBP".b },
      avif: ->(head) { head[4, 4] == "ftyp".b && %w[avif avis].include?(head[8, 4]) }
    }.freeze
    MAX_PIXELS = 100_000_000
    WHITE = [ 255, 255, 255 ].freeze
    JPEG_QUALITY = 85
    # Worker threads inside libvips. A job thread scales one image at a time.
    THREADS = 2
    # A 1 x 1 PNG.
    PROBE_PNG = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC".unpack1("m").freeze

    class << self
      # The Vips module, set up once. Raises ProcessingError when the
      # library is not installed.
      def vips
        @vips ||= begin
          # libvips prints a line to stderr for every damaged file, past the
          # application's log format. The damage is raised as an error and
          # reported anyway. The variable must be set before the library starts.
          ENV["VIPS_WARNING"] ||= "1"
          require "vips"
          raise ProcessingError, "libvips #{Vips.version_string} is too old: 8.13 or newer is needed" unless Vips.at_least_libvips?(8, 13)

          Vips.block_untrusted(true)
          # No operation cache: the files are temporary and never read twice.
          Vips.cache_set_max(0)
          Vips.concurrency_set(THREADS)
          Vips
        end
      rescue LoadError => e
        raise ProcessingError, "libvips is not installed or cannot be loaded: #{e.message.lines.first.to_s.strip.truncate(200)}"
      end

      # The functions of libvips' C interface that open an original and
      # close it again, called here because ruby-vips has no call that closes
      # a picture. blocking: other threads run while a picture is read, as
      # with the gem's operations. A library that lacks one of them is a
      # library that cannot be used (FFI::NotFoundError is a LoadError, which
      # no rescue of StandardError catches).
      def native
        @native ||= begin
          libraries = vips.ffi_libraries.map(&:name)
          Module.new do
            extend FFI::Library
            ffi_lib libraries
            attach_function :vips_image_new_from_file, [ :string, :varargs ], :pointer, blocking: true
            attach_function :vips_thumbnail, [ :string, :pointer, :int, :varargs ], :int, blocking: true
            attach_function :vips_image_copy_memory, [ :pointer ], :pointer, blocking: true
            attach_function :g_object_unref, [ :pointer ], :void
            attach_function :vips_image_get_width, [ :pointer ], :int
            attach_function :vips_image_get_height, [ :pointer ], :int
            # The numbers of the options, asked for by their names.
            attach_function :vips_access_get_type, [], :size_t
            attach_function :vips_size_get_type, [], :size_t
            attach_function :vips_fail_on_get_type, [], :size_t
          end
        end
      rescue LoadError => e
        raise ProcessingError, "libvips lacks a function the application calls: #{e.message.lines.first.to_s.strip.truncate(200)}"
      end

      # nil when an image can be read, otherwise the reason why not. Asked
      # before work that depends on images starts.
      def problem
        Dir.mktmpdir("image-check-") do |dir|
          path = File.join(dir, "probe.png")
          File.binwrite(path, PROBE_PNG)
          new.info(path)
        end
        nil
      rescue Error => e
        e.message
      end
    end

    def format_of(path)
      head = File.binread(path, 16).to_s
      SIGNATURES.each { |format, matches| return format if matches.call(head) }

      raise UnsupportedFormatError, "#{File.basename(path)} is not a JPEG, PNG, GIF, WebP or AVIF image"
    end

    # Format and size, from the file's header.
    def info(path)
      format = format_of(path)
      working_on(path) do |vips|
        width, height = header(vips, path)
        Info.new(format: format, width: width, height: height)
      end
    end

    # Writes a JPEG whose longer side is at most max_side. Never enlarges.
    def resize(path, output:, max_side:)
      image = load(path, box: max_side)
      write_jpeg(image, output)
      Info.new(format: :jpeg, width: image.width, height: image.height)
    end

    # The picture as 8-bit sRGB without transparency, upright, scaled to fit
    # into box x box, in memory: the file is read and closed when this
    # returns. enlarge: also scale a smaller picture up to the box.
    def load(path, box:, enlarge: false)
      format_of(path)
      working_on(path) do |vips|
        header(vips, path)
        image = thumbnail(vips, path, box, enlarge ? :both : :down)
        image = image.colourspace(:srgb) unless image.interpretation == :srgb
        image = image.flatten(background: WHITE) if image.has_alpha?
        image = image.cast(:uchar) unless image.format == :uchar
        image
      end
    end

    def write_jpeg(image, output)
      working_on(output) { image.jpegsave(output.to_s, Q: JPEG_QUALITY, strip: true) }
    end

    # The visual fingerprint of the picture (Images::Fingerprint), under the
    # guards every file gets, from the picture upright, on white, in 8-bit
    # sRGB: the same file gives the same fingerprint, the same picture saved
    # again, smaller or larger, one that is alike.
    def fingerprint(path)
      image = load(path, box: Fingerprint::BOX)
      working_on(path) do
        grey = pixels(image.colourspace(:b_w), Fingerprint::HASH_WIDTH, Fingerprint::HASH_HEIGHT, bands: 1)
        tone = pixels(image, Fingerprint::TONE_SIDE, Fingerprint::TONE_SIDE, bands: 3)
        Fingerprint.from(grey: grey, tone: tone)
      end
    end

    private

    # vips::Image.thumbnail, with the file closed again: the scaled picture
    # is copied into memory, and the picture that reads the file is given
    # back by hand. The gem's own call leaves both, and the operation
    # between them, to the garbage collector.
    #
    # The copy has no tie to the original, and nothing here uses the
    # original once it was given back.
    def thumbnail(vips, path, box, size)
      native = self.class.native
      opened = FFI::MemoryPointer.new(:pointer)
      failed = native.vips_thumbnail(
        path.to_s, opened, box, :string, "height", :int, box,
        :string, "size", :int, GObject::GValue.enum_from_nick(native.vips_size_get_type, size),
        :string, "fail_on", :int, GObject::GValue.enum_from_nick(native.vips_fail_on_get_type, :error), :pointer, nil
      )
      raise vips::Error unless failed.zero?

      original = opened.read_pointer
      copy = native.vips_image_copy_memory(original)
      raise vips::Error if copy.null?

      vips::Image.new(copy)
    ensure
      native.g_object_unref(original) if original
    end

    # The values of the picture forced to width x height, row by row.
    def pixels(image, width, height, bands:)
      image = image.extract_band(0, n: bands) if image.bands > bands
      raise ProcessingError, "the picture has #{image.bands} bands, #{bands} were expected" unless image.bands == bands

      small = image.thumbnail_image(width, height: height, size: :force)
      small = small.cast(:uchar) unless small.format == :uchar
      small.write_to_memory.unpack("C*")
    end

    # [width, height] from the file's header, with the file closed again: the
    # loaders for WebP and GIF hold the canvas or the file from here on.
    def header(vips, path)
      native = self.class.native
      opened = native.vips_image_new_from_file(
        path.to_s, :string, "access", :int, GObject::GValue.enum_from_nick(native.vips_access_get_type, :sequential),
        :string, "fail_on", :int, GObject::GValue.enum_from_nick(native.vips_fail_on_get_type, :error), :pointer, nil
      )
      raise vips::Error if opened.null?

      original = opened
      width = native.vips_image_get_width(original)
      height = native.vips_image_get_height(original)
      if width * height > MAX_PIXELS
        raise ProcessingError, "#{File.basename(path)} has #{width} x #{height} pixels, more than the #{MAX_PIXELS} that are processed"
      end

      [ width, height ]
    ensure
      native.g_object_unref(original) if original
    end

    # The library is resolved before the rescue names its error class, so a
    # missing library is reported as such.
    def working_on(path)
      vips = self.class.vips
      begin
        yield vips
      rescue vips::Error => e
        raise ProcessingError, "libvips could not process #{File.basename(path.to_s)}: #{e.message.lines.first.to_s.strip.truncate(300)}"
      end
    end
  end
end
