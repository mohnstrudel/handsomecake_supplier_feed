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

  # #170: a product taken in for its stock.
  it "lets a person's word stand against every kind of evidence, and names what the shop's pictures lack" do
    shop = ->(similar, prints: true, new_photos: 3) do
      print = Images::Fingerprint.parse("1:#{'0f' * 8}:#{'80' * 48}")
      old = Array.new(3) { |index| Imports::Successors::Evidence::Photo.new(id: "p#{index}", sha256: nil, print: (print if prints)) }
      Imports::Successors::Evidence::Result.new(old_photos: old, new_photos: photos(new_photos), identical: [], similar: old.first(similar).zip(photos(similar)), shared: 0, shared_similar: 0, from_shop: true)
    end
    call = ->(evidence, **options) { described_class.call(candidates: 1, successors: 1, complete: true, evidence: evidence, answer: nil, **options) }

    expect(call.call(shop.call(3))).to have_attributes(join?: true, carrier: "similar_photos")
    expect(call.call(shop.call(3), against: %w[chose_another])).to have_attributes(join?: false, reasons: %w[chose_another])
    expect(call.call(shop.call(2)).reasons).to eq(%w[photos_do_not_carry not_asked])
    expect(call.call(shop.call(0, prints: false)).reasons).to eq(%w[photos_do_not_carry shop_pictures_unread not_asked])
    expect(call.call(shop.call(0, new_photos: 0)).reasons).to eq(%w[photos_do_not_carry no_photos not_asked])
    reasons = %w[shop_pictures_unread not_asked chose_another said_not_listed left_out chosen_elsewhere]
    expect(reasons.map { |code| Imports::Successors.not_joined_text(code) }).to all(match(/ .* /))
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

  # The title, the first evidence (#68; owner, 2026-12-13).
  describe "with a title" do
    def title(left_old: [], left_new: [], named: true)
      Imports::Successors::Titles::Result.new(left: { "old" => left_old, "new" => left_new }, named: { "old" => named, "new" => named })
    end

    def titled(title:, pre_order: true, candidates: 1, successors: 1, complete: true, evidence: self.evidence, answer: nil)
      described_class.call(candidates: candidates, successors: successors, complete: complete, evidence: evidence, answer: answer, title: title, pre_order: pre_order)
    end

    it "joins a pre-order on a title that carries alone, before two identical files" do
      expect(titled(title: title)).to have_attributes(join?: true, carrier: "same_title", reasons: [])
      expect(titled(title: title(left_old: %w[led], left_new: %w[led]), evidence: evidence(identical: 3)).carrier).to eq("same_title")
    end

    it "lets a no, an unsure or a difference on the row keep the title from carrying, and two identical files still carry then" do
      expect(titled(title: title, answer: answer(same_statue: "no", likelihood: 5))).to have_attributes(join?: false, carrier: nil)
      expect(titled(title: title, answer: answer(same_statue: "unsure")).join?).to be(false)
      expect(titled(title: title, answer: answer(differences: [ { "aspect" => "size", "detail" => "Larger." } ])).join?).to be(false)
      expect(titled(title: title, answer: answer(result: "refused"))).to have_attributes(join?: true, carrier: "same_title")
      expect(titled(title: title, evidence: evidence(identical: 2), answer: answer(same_statue: "no"))).to have_attributes(join?: true, carrier: "identical_photos")
    end

    it "leaves the photos and the model as in #20 where a title does not name the character" do
      unnamed = title(named: false)

      expect(titled(title: unnamed, evidence: evidence(identical: 2))).to have_attributes(join?: true, carrier: "identical_photos")
      expect(titled(title: unnamed, evidence: evidence(similar: 3))).to have_attributes(join?: true, carrier: "similar_photos")
      expect(titled(title: unnamed, answer: answer)).to have_attributes(join?: true, carrier: "model")
      expect(titled(title: unnamed)).to have_attributes(join?: false, reasons: %w[photos_do_not_carry not_compared])
    end

    it "makes a word left on one side a person's case, whatever the photos or the model say" do
      differs = title(left_old: %w[deluxe], left_new: [])

      expect(titled(title: differs, evidence: evidence(identical: 3))).to have_attributes(join?: false, carrier: "identical_photos", reasons: %w[title_differs])
      expect(titled(title: differs, evidence: evidence(similar: 3)).join?).to be(false)
      expect(titled(title: differs, answer: answer(likelihood: 100))).to have_attributes(join?: false, carrier: "model", reasons: %w[title_differs])
      expect(titled(title: title(left_old: %w[1:4], left_new: %w[1:6], named: false), evidence: evidence(identical: 2)).reasons).to eq(%w[title_differs])
      expect(titled(title: differs)).to have_attributes(join?: false, reasons: %w[photos_do_not_carry not_compared title_differs])
    end

    it "keeps each hurdle for the title too: two candidates, two successors, an incomplete pair" do
      expect(titled(title: title, candidates: 2)).to have_attributes(join?: false, carrier: "same_title", reasons: %w[several_candidates])
      expect(titled(title: title, successors: 2).reasons).to eq(%w[several_successors])
      expect(titled(title: title, complete: false).reasons).to eq(%w[incomplete])
    end

    describe "where the old listing was no pre-order" do
      it "joins on the title only with at least one identical or similar photo" do
        expect(titled(title: title, pre_order: false)).to have_attributes(join?: false, carrier: nil, reasons: %w[photos_do_not_carry not_compared title_and_photo_needed])
        expect(titled(title: title, pre_order: false, evidence: evidence(identical: 1))).to have_attributes(join?: true, carrier: "same_title", reasons: [])
        expect(titled(title: title, pre_order: false, evidence: evidence(similar: 1))).to have_attributes(join?: true, carrier: "same_title")
      end

      it "never joins on the photos or the model without a title that carries" do
        unnamed = title(named: false)

        expect(titled(title: unnamed, pre_order: false, evidence: evidence(identical: 3))).to have_attributes(join?: false, carrier: "identical_photos", reasons: %w[title_and_photo_needed])
        expect(titled(title: unnamed, pre_order: false, answer: answer(likelihood: 100))).to have_attributes(join?: false, carrier: "model", reasons: %w[title_and_photo_needed])
        expect(titled(title: title, pre_order: false, answer: answer(likelihood: 100))).to have_attributes(join?: false, carrier: "model", reasons: %w[title_and_photo_needed])
        expect(titled(title: title(left_old: %w[ex]), pre_order: false, evidence: evidence(identical: 3)).reasons).to eq(%w[title_differs])
      end

      it "lets a doubt of the model keep the title from carrying, and two identical files carry with the title then" do
        expect(titled(title: title, pre_order: false, evidence: evidence(identical: 1), answer: answer(same_statue: "no")).join?).to be(false)
        expect(titled(title: title, pre_order: false, evidence: evidence(identical: 2), answer: answer(same_statue: "no"))).to have_attributes(join?: true, carrier: "identical_photos")
      end
    end
  end
end
