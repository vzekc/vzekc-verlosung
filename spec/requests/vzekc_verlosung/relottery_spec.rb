# frozen_string_literal: true

require "rails_helper"

describe "Raffling off a won packet" do
  fab!(:winner) { Fabricate(:user, refresh_auto_groups: true) }
  fab!(:category)
  fab!(:topic) { Fabricate(:topic, title: "Lottery with a [special] printer") }
  fab!(:lottery) do
    Fabricate(:lottery, topic: topic, state: "finished", drawn_at: 1.week.ago, results: {})
  end
  fab!(:packet_post) do
    Fabricate(
      :post,
      topic: topic,
      raw: "# Paket 1: Pinwriter\n\nA fine printer\n\n![p7|100x100](upload://abc.jpeg)",
    )
  end
  fab!(:packet) do
    Fabricate(
      :lottery_packet,
      lottery: lottery,
      post: packet_post,
      title: "Pinwriter",
      state: "drawn",
    )
  end
  fab!(:entry) do
    Fabricate(
      :lottery_packet_winner,
      lottery_packet: packet,
      winner: winner,
      fulfillment_state: "received",
      collected_at: 1.day.ago,
    )
  end

  before do
    SiteSetting.vzekc_verlosung_enabled = true
    sign_in(winner)
  end

  def publish(**overrides)
    post "/vzekc-verlosung/lotteries.json",
         params: {
           title: "Pinwriter",
           raw: "Edited description",
           category_id: category.id,
           duration_days: 14,
           packet_mode: "ein",
           source_packet_post_id: packet_post.id,
         }.merge(overrides)
  end

  describe "the prefilled form" do
    it "contains the packet's title, description and photos" do
      get "/vzekc-verlosung/packets/#{packet_post.id}/relottery-draft.json"

      expect(response.status).to eq(200)
      json = response.parsed_body
      expect(json).to include("title" => "Pinwriter", "erhaltungsbericht_required" => true)
      expect(json["raw"]).to include("A fine printer", "upload://abc.jpeg", topic.relative_url)
      expect(json["raw"]).to include("\\[special\\]")
      expect(json["raw"]).not_to include("# Paket 1")
    end

    it "is refused to other users" do
      sign_in(Fabricate(:user))
      get "/vzekc-verlosung/packets/#{packet_post.id}/relottery-draft.json"

      expect(response.status).to eq(422)
    end
  end

  describe "publishing" do
    it "creates a lottery with the single packet and completes the win" do
      publish

      expect(response.status).to eq(200)
      relottery = entry.reload.relottery
      expect(relottery).to have_attributes(packet_mode: "ein", state: "active")
      expect(relottery.topic.user).to eq(winner)
      expect(relottery.lottery_packets.sole.title).to eq("Pinwriter")
      expect(entry).to be_fulfillment_completed
      expect(entry.relottery_url).to eq(relottery.topic.relative_url)
    end

    it "is refused while another lottery for the packet is running" do
      publish
      expect { publish }.not_to change { VzekcVerlosung::Lottery.count }

      expect(response.status).to eq(422)
      expect(response.parsed_body["errors"]).to eq(
        [I18n.t("vzekc_verlosung.errors.relottery_not_possible")],
      )
    end

    it "is possible again after the previous lottery was drawn" do
      publish
      first = entry.reload.relottery
      first.update!(state: "finished", drawn_at: Time.zone.now, results: {})
      publish(title: "Pinwriter once more")

      expect(response.status).to eq(200)
      expect(entry.reload.relotteries.size).to eq(2)
      expect(entry.relottery.id).to be > first.id
    end

    it "is refused for several packets" do
      publish(packet_mode: "mehrere", packets: [{ title: "Other" }])

      expect(response.status).to eq(422)
      expect(entry.reload).to be_received
    end

    it "is refused before the packet was received" do
      entry.update!(fulfillment_state: "won")
      expect { publish }.not_to change { Topic.count }

      expect(response.status).to eq(422)
    end

    it "is possible after the winner wrote a report, which stays linked" do
      report = Fabricate(:topic)
      entry.link_report!(report)
      publish

      expect(response.status).to eq(200)
      expect(entry.reload.erhaltungsbericht_topic_id).to eq(report.id)

      entry.relottery.finish_without_participants!
      expect(entry.reload).to be_fulfillment_completed
    end

    it "is refused to other users" do
      sign_in(Fabricate(:user, refresh_auto_groups: true))
      publish

      expect(response.status).to eq(422)
      expect(entry.reload).to be_received
    end
  end

  describe "the Erhaltungsbericht obligation" do
    let(:relottery) { entry.reload.relottery }

    before { publish }

    it "returns when nobody takes part and leaves again on a restart" do
      relottery.finish_without_participants!
      expect(entry.reload).to be_received

      relottery.reset_to_active!(14)
      expect(entry.reload).to be_fulfillment_completed
    end

    it "stays with the new winner when a later lottery has no participants" do
      relottery.update!(state: "finished", drawn_at: Time.zone.now, results: {})
      publish(title: "Pinwriter once more")
      entry.reload.relottery.finish_without_participants!

      expect(entry.reload).to be_fulfillment_completed
    end

    it "blocks a restart while a later lottery for the packet is running" do
      relottery.finish_without_participants!
      guardian = Guardian.new(winner)
      expect(guardian.can_reset_lottery?(relottery.topic, relottery.reload)).to eq(true)

      publish(title: "Pinwriter once more")
      expect(guardian.can_reset_lottery?(relottery.topic, relottery.reload)).to eq(false)
    end

    it "returns when the new lottery is deleted and leaves again when it is recovered" do
      first_post = relottery.topic.first_post
      PostDestroyer.new(Discourse.system_user, first_post, context: "spec").destroy
      expect(entry.reload).to be_received
      expect(entry).to be_can_relottery

      PostDestroyer.new(Discourse.system_user, first_post.reload, context: "spec").recover
      expect(entry.reload).to be_fulfillment_completed
    end
  end

  it "links the new lottery from the packet and the winner's profile" do
    publish
    url = entry.reload.relottery_url

    get "/vzekc-verlosung/tickets/packet-status/#{packet_post.id}.json"
    expect(response.parsed_body["winners"].first["relottery_url"]).to eq(url)

    get "/vzekc-verlosung/users/#{winner.username}.json"
    expect(response.parsed_body["won_packets"].first["relottery_url"]).to eq(url)
  end
end
