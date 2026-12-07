module Imports
  # The material named in a title. The shop's statues are resin statues; the
  # owner's rule is to say so unless the supplier's listing explicitly names
  # another material for the statue.
  module Material
    DEFAULT = "Resin".freeze
    RESIN = /resin|poly\s*stone|polyurethane|\bPU\b/i
    OTHERS = { "PVC" => /\bPVC\b/i, "Vinyl" => /\bvinyl\b/i, "ABS" => /\bABS\b/ }.freeze

    Result = Data.define(:name, :basis)

    module_function

    # basis: "supplier" when the listing names the material, "default" when
    # the rule supplied it.
    def call(product)
      stated = product.material.to_s
      return Result.new(name: DEFAULT, basis: "supplier") if stated.match?(RESIN)

      other = OTHERS.find { |_name, pattern| stated.match?(pattern) }&.first
      other ||= "PVC" if stated.blank? && product.original_title.to_s.match?(OTHERS.fetch("PVC"))
      other ? Result.new(name: other, basis: "supplier") : Result.new(name: DEFAULT, basis: "default")
    end
  end
end
