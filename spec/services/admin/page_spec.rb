require "rails_helper"

RSpec.describe Admin::Page do
  def at(asked, total) = described_class.of(asked, total: total, per_page: 50)

  it "is the page that was asked for, within the pages there are" do
    expect([ nil, "", "abc", "-3", "0", "1", "2", "3", "99" ].map { |asked| at(asked, 101).page }).to eq([ 1, 1, 1, 1, 1, 1, 2, 3, 3 ])
  end

  it "counts a page that is not full, and one for a list without entries" do
    expect([ 0, 1, 50, 51, 100, 101 ].map { |total| at(nil, total).pages }).to eq([ 1, 1, 1, 2, 2, 3 ])
  end

  it "says what the links of the list need, and nothing else" do
    expect(at("2", 101).to_h).to eq(page: 2, pages: 3, total: 101, per_page: 50)
  end

  it "cuts its entries out of a list" do
    list = (1..101).to_a

    expect(at("1", 101).cut(list)).to eq((1..50).to_a)
    expect(at("3", 101).cut(list)).to eq([ 101 ])
    expect(at("5", 0).cut([])).to eq([])
  end
end
