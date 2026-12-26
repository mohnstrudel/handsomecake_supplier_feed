require "rails_helper"

RSpec.describe OptionValues do
  def words(*values) = Struct.new(:options) { include OptionValues }.new(values.map { |value| { "name" => "Version", "value" => value } }).option_values

  it "puts the options of a variant into words, in the shop's order, without one that has no value" do
    expect(words("Regular", "1:6")).to eq("Regular / 1:6")
    expect(words("Regular", nil)).to eq("Regular")
  end

  it "has no words for the one variant of a product without options" do
    expect([ words("Default Title"), words, words(nil) ]).to all(be_nil)
  end
end
