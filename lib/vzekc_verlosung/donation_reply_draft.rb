# frozen_string_literal: true

module VzekcVerlosung
  # Drafts the club's reply to a donation offer from the raw messages of an
  # email thread. The facilitator edits and sends the draft from the mail client.
  #
  # Claude receives the donor's latest message, the earlier messages of the
  # thread and the attached texts and PDFs. Photos are counted and other files
  # named, their content stays here.
  class DonationReplyDraft
    MODEL = :"claude-opus-5-5"
    MAX_TOKENS = 4000

    # Seconds for the whole draft; Herold gives an app 15 s to answer.
    TIME_BUDGET = 13

    # The kinds of reply the instructions define. "andere" means no draft.
    NO_DRAFT = "andere"
    KINDS = ["abholung", "marktplatz", "bewertung", NO_DRAFT].freeze

    FORMS = {
      "formal" => "Verwende in der Antwort Sie.",
      "informal" => "Verwende in der Antwort Du.",
    }.freeze

    MAX_MESSAGE_CHARS = 20_000
    MAX_HISTORY_CHARS = 60_000
    MAX_TEXT_FILE_CHARS = 20_000
    MAX_PDF_BYTES = 4.megabytes
    MAX_FILES = 5

    SCHEMA = {
      type: "object",
      additionalProperties: false,
      required: %w[art antwort],
      properties: {
        art: {
          type: "string",
          enum: KINDS,
        },
        antwort: {
          type: "string",
        },
      },
    }.freeze

    # The draft could not be created: Claude is unreachable, declined the
    # request or answered without a usable text.
    class Failed < StandardError
    end

    # position: 1-based index of the answered message in the raw messages
    Result = Struct.new(:position, :text, keyword_init: true)

    # @param raw_messages [Array<String>] RFC 822 sources of the thread's messages
    # @param form [String] "formal" (Sie) or "informal" (Du)
    # @param user [User, nil] The facilitator; their addresses count as the club's
    def initialize(raw_messages, form:, user: nil)
      @raw_messages = raw_messages
      @form_instruction = FORMS.fetch(form)
      @user = user
    end

    # @return [Result, nil] nil when the thread is not an offer to answer
    # @raise [Failed]
    def call
      @deadline = now + TIME_BUDGET
      messages = DonationEmailImport.new(@raw_messages, @user).parse_messages
      offer = messages.reject(&:club).last
      return nil unless offer

      reply = draft(offer, messages.take_while { _1 != offer })
      return nil if reply["art"] == NO_DRAFT

      text = reply["antwort"].to_s.strip
      raise Failed, "empty or malformed draft" if text.empty? || text.match?(%r{</?\w+>})
      Result.new(position: offer.position, text: text)
    end

    private

    # Claude rejects a request with a PDF it cannot open, so a rejected request
    # is repeated without the PDFs.
    def draft(offer, earlier)
      require "anthropic"

      texts, documents = read_files([offer, *earlier.reverse.reject(&:club)])
      prompt = { type: "text", text: build_prompt(offer, earlier, texts) }
      begin
        request([*documents, prompt])
      rescue Anthropic::Errors::BadRequestError
        raise if documents.empty?
        documents = []
        retry
      end
    rescue Anthropic::Errors::Error => e
      raise Failed, e.class.name
    end

    def request(content)
      message =
        Anthropic::Client
          .new(
            api_key: SiteSetting.vzekc_verlosung_anthropic_api_key,
            timeout: [@deadline - now, 1].max,
            max_retries: 0,
          )
          .beta
          .messages
          .create(
            model: MODEL,
            max_tokens: MAX_TOKENS,
            system_: [{ type: "text", text: instructions, cache_control: { type: "ephemeral" } }],
            messages: [{ role: "user", content: content }],
            output_config: {
              effort: :low,
              format_: {
                type: :json_schema,
                schema: SCHEMA,
              },
            },
            betas: ["server-side-fallback-2026-07-01"],
            fallbacks: :default,
          )
      raise Failed, "stop reason #{message.stop_reason}" if message.stop_reason != :end_turn

      JSON.parse(message.content.filter_map { _1.text if _1.type == :text }.join)
    rescue JSON::ParserError
      raise Failed, "response is not JSON"
    end

    def instructions
      examples = SiteSetting.vzekc_verlosung_donation_reply_examples.strip
      rules = SiteSetting.vzekc_verlosung_donation_reply_instructions.strip
      examples.empty? ? rules : "#{rules}\n\n# Beispiele\n\n#{examples}"
    end

    def build_prompt(offer, earlier, texts)
      parts = ["Entwirf die Antwort auf diese Mail."]
      history = render_history(earlier)
      parts << "<verlauf>\n#{history}\n</verlauf>" if history.present?
      parts << "<mail>\n#{render(offer)}\n</mail>"
      parts.concat(texts)
      parts << @form_instruction
      parts.join("\n\n")
    end

    # The earlier messages in chronological order, the latest ones first in line
    # for the available space.
    def render_history(messages)
      space = MAX_HISTORY_CHARS
      messages
        .reverse
        .map { render(_1) }
        .take_while { (space -= _1.length) >= 0 }
        .reverse
        .join("\n\n---\n\n")
    end

    def now
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def render(message)
      header = [
        "Von: #{message.from_name} <#{message.from_email}>",
        "Betreff: #{message.subject}",
        "Angehängte Bilder: #{message.images.size}",
      ]
      if message.files.any?
        header << "Angehängte Dateien: #{message.files.map { filename(_1) }.join(", ")}"
      end
      "#{header.join("\n")}\n\n#{message.full_text.first(MAX_MESSAGE_CHARS)}"
    end

    # Splits the readable attachments into text blocks and PDF documents, those
    # of the first message first. An attachment that cannot be decoded is skipped.
    def read_files(messages)
      texts = []
      documents = []
      messages
        .flat_map(&:files)
        .each do |part|
          break if texts.size + documents.size >= MAX_FILES
          data = part.body.decoded

          if part.mime_type == "application/pdf" || filename(part).downcase.end_with?(".pdf")
            next if data.bytesize > MAX_PDF_BYTES || !data.b.start_with?("%PDF-")
            documents << {
              type: "document",
              title: filename(part).first(200),
              source: {
                type: "base64",
                media_type: "application/pdf",
                data: Base64.strict_encode64(data),
              },
            }
          elsif part.mime_type.to_s.start_with?("text/")
            text = to_utf8(data, part.charset).first(MAX_TEXT_FILE_CHARS)
            texts << "<anhang>\nName: #{filename(part)}\n\n#{text}\n</anhang>"
          end
        rescue StandardError => e
          Rails.logger.warn("Skipping attachment for reply draft: #{e.class}")
        end
      [texts, documents]
    end

    # Text without a usable charset declaration is UTF-8 when it is valid as
    # such, Windows-1252 otherwise.
    def to_utf8(data, charset)
      utf8 = data.dup.force_encoding(Encoding::UTF_8)
      return utf8 if utf8.valid_encoding?

      declared =
        begin
          Encoding.find(charset.to_s)
        rescue StandardError
          nil
        end
      declared = nil if [Encoding::UTF_8, Encoding::US_ASCII].include?(declared)
      data
        .dup
        .force_encoding(declared || Encoding::Windows_1252)
        .encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
    end

    def filename(part)
      part.filename.to_s.scrub.presence || part.mime_type.to_s
    end
  end
end
