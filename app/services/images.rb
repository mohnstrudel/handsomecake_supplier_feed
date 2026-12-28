# Working with the files behind the stored image URLs. Only URLs and hashes
# are kept; a downloaded file lives in a temporary file and is removed again.
module Images
  class Error < StandardError; end
  # The URL answered, but not with an image.
  class NotAnImageError < Error; end
  # The host answered with a web page in place of a picture: a notice, or a
  # check of who asks. Nothing is known of the picture (Images::SmallFile).
  class PageInsteadError < NotAnImageError; end
  # The file is none of the image formats the application reads.
  class UnsupportedFormatError < Error; end
  # libvips is missing or could not read or write the file.
  class ProcessingError < Error; end
  # A picture that should be small is not (Images::SmallFile).
  class TooLargeError < Error; end

  # A fetched file is not the one the content review approved
  # (Images::ReviewedFile): it is not shown to a model, and the review of
  # its product is due again (Imports::Pipeline). image: the supplier's
  # image row.
  class ChangedError < Error
    attr_reader :image

    def initialize(image)
      @image = image
      super("Image #{image.id} changed at the supplier after its content review; it has to be reviewed again.")
    end
  end
end
