# Records the pauses the HTTP client asked for instead of sleeping.
module NetworkStubs
  # A documentation-free, publicly routable address used as the fake DNS answer.
  PUBLIC_ADDRESS = "93.184.216.34".freeze

  def self.sleeps
    @sleeps ||= []
  end
end
