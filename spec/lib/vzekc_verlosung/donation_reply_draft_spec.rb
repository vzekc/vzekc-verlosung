# frozen_string_literal: true

require "rails_helper"

describe VzekcVerlosung::DonationReplyDraft do
  let(:api_url) { "https://api.anthropic.com/v1/messages" }
  let(:offer) { eml("Ich verschenke einen C64 in 12345 Musterstadt.", date: "10:00") }

  before do
    SiteSetting.vzekc_verlosung_enabled = true
    SiteSetting.vzekc_verlosung_anthropic_api_key = "test-key"
    SiteSetting.vzekc_verlosung_email_import_club_domains = "club.example"
    SiteSetting.vzekc_verlosung_donation_reply_instructions = "REGELN"
  end

  def eml(text, from: "Erika Beispiel <erika@example.com>", date: "10:00", files: [])
    mail = Mail.new
    mail.from = from
    mail.to = "info@club.example"
    mail.subject = "Rechner"
    mail["Date"] = "Mon, 14 Dec 2026 #{date}:00 +0100"
    mail.text_part = Mail::Part.new { body text }
    files.each do |name, type, content|
      mail.attachments[name] = { mime_type: type, content: content }
    end
    mail.to_s
  end

  def stub_claude(art: "abholung", antwort: "Hallo Frau Beispiel", **overrides)
    body = {
      id: "msg_1",
      type: "message",
      role: "assistant",
      model: "claude-opus-5-5",
      stop_reason: "end_turn",
      stop_sequence: nil,
      usage: {
        input_tokens: 1,
        output_tokens: 1,
      },
      content: [
        { type: "thinking", thinking: "", signature: "s" },
        { type: "text", text: { art: art, antwort: antwort }.to_json },
      ],
    }.merge(overrides)
    stub_request(:post, api_url)
      .with { |request| @request = JSON.parse(request.body) }
      .to_return(status: 200, headers: { "Content-Type" => "application/json" }, body: body.to_json)
  end

  def draft(*messages, form: "formal")
    described_class.new(messages, form: form).call
  end

  def prompt
    @request["messages"].first["content"].last["text"]
  end

  it "drafts a reply to the donor's latest message" do
    stub_claude

    result =
      draft(
        eml("PS: Er steht im Keller.", date: "12:00"),
        offer,
        eml("Danke, ich kümmere mich.", from: "hans@club.example", date: "13:00"),
      )

    expect(result.position).to eq(1)
    expect(result.text).to eq("Hallo Frau Beispiel")
    expect(prompt).to match(%r{<verlauf>.*Musterstadt.*</verlauf>.*<mail>.*Keller.*</mail>}m)
    expect(prompt).not_to include("kümmere mich")
  end

  it "asks for a structured answer with the configured rules and examples" do
    SiteSetting.vzekc_verlosung_donation_reply_examples = "<beispiel>X</beispiel>"
    stub_claude

    draft(offer)

    expect(@request["model"]).to eq("claude-opus-5-5")
    expect(@request["output_config"]["effort"]).to eq("low")
    expect(@request["output_config"]["format"]["type"]).to eq("json_schema")
    expect(@request["fallbacks"]).to eq("default")
    expect(@request["system"].first["text"]).to eq(
      "REGELN\n\n# Beispiele\n\n<beispiel>X</beispiel>",
    )
  end

  it "states the requested form of address" do
    stub_claude

    draft(offer, form: "formal")
    expect(prompt).to end_with("Verwende in der Antwort Sie.")

    draft(offer, form: "informal")
    expect(prompt).to end_with("Verwende in der Antwort Du.")
  end

  it "sends texts and PDFs, names other files and only counts photos" do
    stub_claude

    draft(
      eml(
        "Liste anbei.",
        files: [
          ["liste.txt", "text/plain; charset=UTF-8", "Amiga 500, defekt"],
          ["liste.pdf", "application/pdf", "%PDF-1.4 x"],
          %w[liste.xlsx application/vnd.ms-excel binary],
          ["foto.jpg", "image/jpeg", "j" * 20_000],
        ],
      ),
    )

    content = @request["messages"].first["content"]
    expect(content.map { _1["type"] }).to eq(%w[document text])
    expect(Base64.decode64(content.first["source"]["data"])).to eq("%PDF-1.4 x")
    expect(prompt).to include("Amiga 500, defekt", "Angehängte Bilder: 1", "liste.xlsx")
    expect(@request.to_json).not_to include("jjjj", Base64.strict_encode64("binary"))
  end

  it "keeps the text of forwarded offers" do
    stub_claude
    forward = ->(device) do
      "Von: Max <max@example.org>\nBetreff: Angebot\n\nIch verschenke einen #{device}."
    end

    result =
      draft(
        eml(forward.call("PET 2001"), date: "10:00"),
        eml(forward.call("Amiga 500"), date: "11:00"),
      )

    expect(result.position).to eq(2)
    expect(prompt).to match(%r{<verlauf>.*PET 2001.*</verlauf>.*<mail>.*Amiga 500.*</mail>}m)
  end

  it "prefers the attachments of the answered message and the latest history" do
    stub_claude
    old = 5.times.map { |i| ["alt#{i}.txt", "text/plain; charset=UTF-8", "ALT#{i}"] }

    draft(
      *4.times.map { |i| eml("NR#{i} #{"x" * 19_000}", date: "0#{i}:00") },
      eml("Angebot", date: "10:00", files: old),
      eml("Liste", date: "11:00", files: [["neu.txt", "text/plain; charset=UTF-8", "NEU"]]),
    )

    expect(prompt).to include("NEU", "NR3", "ALT3")
    expect(prompt).not_to include("NR0")
    expect(prompt).not_to match(/^ALT4/)
  end

  it "reads Latin-1 texts and skips attachments it cannot decode" do
    stub_claude
    latin1 = Base64.strict_encode64("Gerät".encode("ISO-8859-1"))
    raw = <<~EML
      From: erika@example.com
      To: info@club.example
      Subject: Rechner
      MIME-Version: 1.0
      Content-Type: multipart/mixed; boundary=b

      --b
      Content-Type: text/plain; charset=UTF-8

      Liste anbei.
      --b
      Content-Type: text/plain; name=a.txt
      Content-Disposition: attachment; filename=a.txt
      Content-Transfer-Encoding: base64

      #{latin1}
      --b
      Content-Type: text/plain; name=b.txt
      Content-Disposition: attachment; filename=b.txt
      Content-Transfer-Encoding: x-unknown

      foo
      --b--
    EML

    expect(draft(raw).text).to be_present
    expect(prompt).to include("Gerät")
  end

  it "repeats a rejected request without the PDFs" do
    bodies = []
    ok = { art: "abholung", antwort: "Hallo" }.to_json
    stub_request(:post, api_url)
      .with { |request| bodies << request.body }
      .to_return(
        { status: 400, headers: { "Content-Type" => "application/json" }, body: "{}" },
        {
          status: 200,
          headers: {
            "Content-Type" => "application/json",
          },
          body: {
            id: "m",
            type: "message",
            role: "assistant",
            model: "claude-opus-5-5",
            stop_reason: "end_turn",
            content: [{ type: "text", text: ok }],
            usage: {
              input_tokens: 1,
              output_tokens: 1,
            },
          }.to_json,
        },
      )

    result = draft(eml("Liste", files: [["liste.pdf", "application/pdf", "%PDF-1.4 x"]]))

    expect(result.text).to eq("Hallo")
    expect(bodies.uniq.map { _1.include?('"document"') }).to eq([true, false])
  end

  it "returns nothing when the thread is not an offer" do
    stub_claude(art: "andere", antwort: "")

    expect(draft(offer)).to be_nil
  end

  it "returns nothing for a thread without a donor" do
    request = stub_claude

    expect(draft(eml("Intern", from: "hans@club.example"))).to be_nil
    expect(request).not_to have_been_requested
  end

  it "fails on refusals, cut-off answers and malformed drafts" do
    stub_claude(stop_reason: "refusal", content: [])
    expect { draft(offer) }.to raise_error(described_class::Failed)

    stub_claude(stop_reason: "max_tokens", content: [{ type: "text", text: '{"art":' }])
    expect { draft(offer) }.to raise_error(described_class::Failed)

    stub_claude(antwort: "Hallo</antwort>")
    expect { draft(offer) }.to raise_error(described_class::Failed)

    stub_claude(antwort: " ")
    expect { draft(offer) }.to raise_error(described_class::Failed)
  end

  it "fails after a single attempt when Claude is unavailable" do
    request = stub_request(:post, api_url).to_return(status: 529, body: "{}")
    expect { draft(offer) }.to raise_error(described_class::Failed)
    expect(request).to have_been_requested.once

    stub_request(:post, api_url).to_timeout
    expect { draft(offer) }.to raise_error(described_class::Failed)
  end
end
