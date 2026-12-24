module InventoryFiles
  # A file is not made, or not given out. codes: why, each with its sentence in Admin::InventoryFilesHelper.
  class Refused < StandardError
    attr_reader :codes

    def initialize(*codes)
      @codes = codes.flatten
      super("The stock file is refused: #{@codes.join(', ')}.")
    end
  end
end
