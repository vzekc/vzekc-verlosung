# frozen_string_literal: true

require "rails_helper"

describe "Passing on a won packet" do
  fab!(:owner, :user)
  fab!(:drawn_winner, :user)
  fab!(:recipient, :user)
  fab!(:topic) { Fabricate(:topic, user: owner) }
  fab!(:lottery) do
    Fabricate(:lottery, topic: topic, state: "finished", drawn_at: 1.day.ago, results: {})
  end
  fab!(:packet) do
    Fabricate(
      :lottery_packet,
      lottery: lottery,
      post: Fabricate(:post, topic: topic, user: owner),
      state: "drawn",
      quantity: 2,
    )
  end
  fab!(:entry) do
    Fabricate(
      :lottery_packet_winner,
      lottery_packet: packet,
      winner: drawn_winner,
      winner_pm_topic: Fabricate(:private_message_topic, user: owner),
    )
  end

  before { SiteSetting.vzekc_verlosung_enabled = true }

  def transfer(**overrides)
    post "/vzekc-verlosung/packets/#{packet.post_id}/transfer.json",
         params: { instance_number: 1, username: recipient.username, reason: "Too far away" }.merge(
           overrides,
         )
  end

  context "when the lottery owner passes the packet on" do
    before { sign_in(owner) }

    it "makes the recipient the winner and records the transfer" do
      transfer

      expect(response.status).to eq(200)
      expect(response.parsed_body["winners"].first).to include(
        "username" => recipient.username,
        "transferred_from" => drawn_winner.username,
        "fulfillment_state" => "won",
      )
      expect(entry.reload.winner).to eq(recipient)
      expect(entry.packet_transfers.sole).to have_attributes(
        from_user: drawn_winner,
        to_user: recipient,
        transferred_by: owner,
        reason: "Too far away",
      )
    end

    it "sends a PM to both users and links the recipient's PM to the packet" do
      old_pm_id = entry.winner_pm_topic_id
      transfer

      logs = VzekcVerlosung::NotificationLog.where(success: true)
      expect(logs.pluck(:notification_type, :recipient_user_id)).to contain_exactly(
        ["packet_transfer_received", recipient.id],
        ["packet_transfer_given", drawn_winner.id],
      )
      pm = entry.reload.winner_pm_topic
      expect(pm.id).not_to eq(old_pm_id)
      expect(pm.allowed_users).to contain_exactly(owner, recipient)
      expect(pm.first_post.raw).to include("> Too far away", drawn_winner.username)
    end

    it "sends the owner no PM when they take the packet themselves" do
      transfer(username: owner.username)

      expect(response.status).to eq(200)
      expect(entry.reload).to have_attributes(winner: owner, winner_pm_topic_id: nil)
      expect(VzekcVerlosung::NotificationLog.pluck(:notification_type)).to eq(
        ["packet_transfer_given"],
      )
    end

    it "names the drawn winner after a second transfer" do
      transfer
      transfer(username: Fabricate(:user).username)

      expect(response.parsed_body["winners"].first["transferred_from"]).to eq(drawn_winner.username)
    end

    it "requires a reason" do
      transfer(reason: " ")

      expect(response.status).to eq(422)
      expect(entry.reload.winner).to eq(drawn_winner)
    end

    it "rejects a recipient who already won the packet" do
      Fabricate(
        :lottery_packet_winner,
        lottery_packet: packet,
        winner: recipient,
        instance_number: 2,
      )
      transfer

      expect(response.status).to eq(422)
      expect(entry.reload.winner).to eq(drawn_winner)
    end

    it "rejects a recipient who cannot take part in lotteries" do
      members = Fabricate(:group, users: [owner, drawn_winner])
      SiteSetting.vzekc_verlosung_members_group_names = members.name
      transfer

      expect(response.status).to eq(422)
      expect(entry.reload.winner).to eq(drawn_winner)
    end

    %w[shipped received completed unclaimed].each do |state|
      it "rejects a packet that is #{state}" do
        entry.update!(fulfillment_state: state)
        transfer

        expect(response.status).to eq(422)
        expect(entry.reload.winner).to eq(drawn_winner)
      end
    end
  end

  context "when the winner tries to pass the packet on" do
    it "is forbidden" do
      sign_in(drawn_winner)
      transfer

      expect(response.status).to eq(403)
      expect(entry.reload.winner).to eq(drawn_winner)
    end
  end

  context "with luck statistics" do
    before do
      [drawn_winner, recipient].each do |user|
        VzekcVerlosung::LotteryTicket.create!(post_id: packet.post_id, user_id: user.id)
      end
      packet.update!(quantity: 1)
      entry.transfer_to!(recipient, by: owner, reason: "Too far away")
      sign_in(owner)
    end

    it "counts the draw for the drawn winner" do
      get "/vzekc-verlosung/users/#{drawn_winner.username}.json"
      expect(response.parsed_body["luck"]).to include("wins" => 1, "luck" => 0.5)

      get "/vzekc-verlosung/users/#{recipient.username}.json"
      expect(response.parsed_body["luck"]).to include("wins" => 0, "luck" => -0.5)

      get "/vzekc-verlosung/history/leaderboard.json"
      expect(response.parsed_body["luckiest"].map { |e| e["user"]["id"] }).to eq([drawn_winner.id])
    end
  end
end
