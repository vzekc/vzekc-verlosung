# frozen_string_literal: true

require "rails_helper"

describe Jobs::VzekcVerlosungDonationReminder do
  fab!(:facilitator) { Fabricate(:user, name: "Hans Beispiel") }
  fab!(:topic) { Fabricate(:topic, title: "Großer Plotter in 12345 Musterstadt") }
  fab!(:donation) do
    Fabricate(
      :donation,
      topic: topic,
      creator_user_id: facilitator.id,
      state: "open",
      published_at: 8.days.ago,
      donor_name: "Erika Beispiel",
    )
  end

  before do
    SiteSetting.vzekc_verlosung_enabled = true
    SiteSetting.vzekc_verlosung_reminder_hour = Time.zone.now.hour
  end

  def execute
    described_class.new.execute({})
  end

  def messages
    Topic.private_messages
  end

  it "sends the facilitator one message with a text for the donor" do
    expect { execute }.to change { messages.count }.by(1)

    pm = messages.order(:id).last
    expect(pm.allowed_users).to include(facilitator)
    expect(pm.title).to include(topic.title)
    expect(pm.title + pm.first_post.raw).not_to match(/translation missing|%\{/i)
    expect(pm.first_post.raw).to include(
      "> Hallo Erika Beispiel,",
      "eBay",
      "> Hans Beispiel",
      topic.relative_url,
    )

    expect { execute }.not_to change { messages.count }
  end

  it "addresses a donor without a recorded name" do
    donation.update!(donor_name: nil)

    execute

    expect(messages.order(:id).last.first_post.raw).to include("> Hallo,")
  end

  it "waits a week after publication" do
    donation.update!(published_at: 6.days.ago)

    expect { execute }.not_to change { messages.count }
  end

  it "reports a missing picker once the only offer is retracted" do
    offer = Fabricate(:pickup_offer, donation: donation)
    execute
    expect(messages.pluck(:title)).to contain_exactly(a_string_starting_with("Select a picker"))

    offer.destroy!
    execute
    expect(messages.order(:id).last.title).to start_with("No picker found")
  end

  describe "selecting a picker" do
    before { SiteSetting.vzekc_verlosung_reminder_hour = (Time.zone.now.hour + 2) % 24 }

    it "asks once, a day after publication, at any hour" do
      donation.update!(published_at: 23.hours.ago)
      offers = Fabricate.times(2, :pickup_offer, donation: donation)
      expect { execute }.not_to change { messages.count }

      donation.update!(published_at: 25.hours.ago)
      expect { execute }.to change { messages.count }.by(1)

      pm = messages.order(:id).last
      expect(pm.title).to eq("Select a picker: #{topic.title}")
      expect(pm.allowed_users).to include(facilitator)
      expect(pm.first_post.raw).to include("2 members", *offers.map { _1.user.username })
      expect(pm.first_post.raw).not_to match(/translation missing|%\{/i)

      expect { execute }.not_to change { messages.count }
    end

    it "stays quiet without pickup offers" do
      donation.update!(published_at: 25.hours.ago)

      expect { execute }.not_to change { messages.count }
    end
  end

  it "ignores donations that are not open, and other hours" do
    donation.update!(state: "assigned")
    expect { execute }.not_to change { messages.count }

    donation.update!(state: "open")
    SiteSetting.vzekc_verlosung_reminder_hour = (Time.zone.now.hour + 2) % 24
    expect { execute }.not_to change { messages.count }
  end

  it "skips donations whose topic was deleted" do
    topic.trash!

    expect { execute }.not_to change { messages.count }
  end
end
