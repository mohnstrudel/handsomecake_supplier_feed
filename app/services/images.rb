# Working with the files behind the stored image URLs. Only URLs and hashes
# are kept; a downloaded file lives in a temporary file and is removed again.
module Images
  class Error < StandardError; end
  # The URL answered, but not with an image.
  class NotAnImageError < Error; end
  # The file is none of the image formats the application reads.
  class UnsupportedFormatError < Error; end
  # libvips is missing or could not read or write the file.
  class ProcessingError < Error; end
end
