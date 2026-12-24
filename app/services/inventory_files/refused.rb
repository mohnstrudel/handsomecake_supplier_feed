module InventoryFiles
  # A file is not made, or not given out. codes: why, each with its sentence
  # in Admin::InventoryFilesHelper. missing: the columns of ours a pasted
  # header line lacks (Header).
  class Refused < StandardError
    attr_reader :codes, :missing

    def initialize(*codes, missing: [])
      @missing = missing
      @codes = codes.flatten
      super("The stock file is refused: #{@codes.join(', ')}.")
    end
  end
end
