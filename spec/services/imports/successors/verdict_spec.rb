require "rails_helper"

RSpec.describe Imports::Successors::Verdict do
  def photos(count) = Array.new(count) { |index| Imports::Successors::Evidence::Photo.new(id: index, sha256: format("%064x", index), print: nil) }

  # identical and similar pairs, as many as stated.
  def evidence(identical: 0, similar: 0, photos: 3)
    Imports::Successors::Evidence::Result.new(
      old_photos: self.photos(photos), new_photos: self.photos(photos), identical: Array.new(identical) { [ nil, nil ] },
      similar: Array.new(similar) { [ nil, nil ] }, shared: 0, shared_similar: 0
    )
  end

  def answer(same_statue: "yes", likelihood: 95, differences: [], result: "answered", photos: { "old" => 3, "new" => 3 })
    { "result" => result, "prompt_version" => "1", "model" => "gpt-6-luna", "photos" => photos, "same_statue" => same_statue, "likelihood" => likelihood, "differences" => differences }
  end

  def verdict(candidates: 1, successors: 1, complete: true, evidence: self.evidence, answer: nil)
    described_class.call(candidates: candidates, successors: successors, complete: complete, evidence: evidence, answer: answer)
  end

  it "words the hurdles a person reads with the thresholds in force" do
    texts = Imports::Successors::NOT_JOINED

    expect(texts["photos_do_not_carry"]).to include("#{Imports::Successors::Evidence::SAME_FILES} identical files", "#{Imports::Successors::Evidence::ALIKE} identical and similar")
    expect(texts["comparison_doubts"]).to include("at least #{described_class::MIN_LIKELIHOOD}")
    expect(texts.keys).to include(*%w[several_candidates several_successors incomplete no_photos not_compared comparison_refused photos_unavailable switch_off])
  end

  it "joins on each kind of evidence alone, and says which" do
    expect(verdict(evidence: evidence(identical: 2))).to have_attributes(join?: true, carrier: "identical_photos", reasons: [])
    expect(verdict(evidence: evidence(similar: 3))).to have_attributes(join?: true, carrier: "similar_photos")
    expect(verdict(evidence: evidence(identical: 1, similar: 2))).to have_attributes(join?: true, carrier: "similar_photos")
    expect(verdict(answer: answer)).to have_attributes(join?: true, carrier: "model")
  end

  it "takes the first kind that carries" do
    expect(verdict(evidence: evidence(identical: 2, similar: 3), answer: answer).carrier).to eq("identical_photos")
    expect(verdict(evidence: evidence(similar: 3), answer: answer).carrier).to eq("similar_photos")
  end

  it "does not join without any evidence" do
    result = verdict(evidence: evidence(identical: 1, similar: 1))

    expect(result).to have_attributes(join?: false, carrier: nil)
    expect(result.reasons).to eq(%w[photos_do_not_carry not_compared])
  end

  it "takes the model's 90 as one hurdle among others, never as enough alone" do
    expect(verdict(answer: answer(likelihood: 89))).to have_attributes(join?: false, reasons: %w[photos_do_not_carry comparison_doubts])
    expect(verdict(answer: answer(likelihood: 90)).join?).to be(true)
    expect(verdict(answer: answer(same_statue: "unsure", likelihood: 99)).join?).to be(false)
    expect(verdict(answer: answer(differences: [ { "aspect" => "paint", "detail" => "Another colour." } ])).join?).to be(false)
    expect(verdict(answer: answer(likelihood: nil)).join?).to be(false)
    expect(verdict(answer: answer(photos: { "old" => 0, "new" => 3 })).join?).to be(false)
    expect(verdict(answer: answer, candidates: 2)).to have_attributes(join?: false, carrier: "model", reasons: %w[several_candidates])
    expect(verdict(answer: answer, successors: 2)).to have_attributes(join?: false, reasons: %w[several_successors])
    expect(verdict(answer: answer, complete: false)).to have_attributes(join?: false, reasons: %w[incomplete])
  end

  it "never joins on a refusal, a photo that could not be had or no photos" do
    expect(verdict(answer: answer(result: "refused"))).to have_attributes(join?: false, reasons: %w[photos_do_not_carry comparison_refused])
    expect(verdict(answer: answer(result: "unavailable"))).to have_attributes(join?: false, reasons: %w[photos_do_not_carry photos_unavailable])
    expect(verdict(evidence: evidence(photos: 0))).to have_attributes(join?: false, reasons: %w[photos_do_not_carry no_photos not_compared])
  end

  it "keeps each hurdle for the photos too: two candidates, two successors, an incomplete pair" do
    carried = evidence(identical: 2)

    expect(verdict(evidence: carried, candidates: 2)).to have_attributes(join?: false, carrier: "identical_photos", reasons: %w[several_candidates])
    expect(verdict(evidence: carried, successors: 3).reasons).to eq(%w[several_successors])
    expect(verdict(evidence: carried, complete: false).reasons).to eq(%w[incomplete])
  end

  it "lets a no, an unsure or a difference on the row stand against similar photos, not against identical files" do
    similar = evidence(identical: 1, similar: 2)

    expect(verdict(evidence: similar, answer: answer(same_statue: "no", likelihood: 10)).join?).to be(false)
    expect(verdict(evidence: similar, answer: answer(same_statue: "unsure")).join?).to be(false)
    expect(verdict(evidence: similar, answer: answer(differences: [ { "aspect" => "base", "detail" => "Another base." } ])).join?).to be(false)
    expect(verdict(evidence: similar, answer: answer(likelihood: 40))).to have_attributes(join?: true, carrier: "similar_photos")
    expect(verdict(evidence: similar, answer: answer(result: "refused")).carrier).to eq("similar_photos")
    expect(verdict(evidence: evidence(identical: 2), answer: answer(same_statue: "no")).carrier).to eq("identical_photos")
  end
end
