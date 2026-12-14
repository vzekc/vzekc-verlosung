# frozen_string_literal: true

RSpec.describe VzekcVerlosung::PickupOffersController do
  fab!(:facilitator) { Fabricate(:user, trust_level: TrustLevel[2]) }
  fab!(:picker1, :user)
  fab!(:picker2, :user)
  fab!(:topic) { Fabricate(:topic, user: facilitator) }
  fab!(:donation) do
    Fabricate(:donation, creator_user_id: facilitator.id, state: "open", topic_id: topic.id)
  end

  before { SiteSetting.vzekc_verlosung_enabled = true }

  describe "#create" do
    fab!(:open_donation) do
      Fabricate(
        :donation,
        topic: Fabricate(:topic, user: facilitator),
        creator_user_id: facilitator.id,
        state: "open",
        published_at: 23.hours.ago,
      )
    end

    def offer_pickup(user)
      sign_in(user)
      post "/vzekc-verlosung/donations/#{open_donation.id}/pickup-offers.json"
      expect(response.status).to eq(200)
    end

    it "asks the facilitator to select a picker for offers made after the first day" do
      expect { offer_pickup(picker1) }.not_to change { Topic.private_messages.count }

      open_donation.update!(published_at: 25.hours.ago)
      expect { offer_pickup(picker2) }.to change { Topic.private_messages.count }.by(1)

      pm = Topic.private_messages.order(:id).last
      expect(pm.allowed_users).to include(facilitator)
      expect(pm.first_post.raw).to include(picker1.username, picker2.username)
      expect(VzekcVerlosung::Donation.needs_picker_selection_reminder).to be_empty
    end
  end

  describe "#index" do
    it "includes the pickup statistics for each offerer" do
      Fabricate(:pickup_offer, donation: donation, user: picker1)
      previous = Fabricate(:donation, creator_user_id: facilitator.id)
      Fabricate(:pickup_offer, donation: previous, user: picker1, state: "picked_up")

      sign_in(facilitator)
      get "/vzekc-verlosung/donations/#{donation.id}/pickup-offers.json"

      expect(response.status).to eq(200)
      offer = response.parsed_body["offers"].first
      expect(offer["user"]["pickup_stats"]).to include("pending" => 1, "balance" => 1)
    end

    it "includes the distance from the offerer's nearest home location" do
      # Home locations are parsed by the vzekc-map plugin, which CI does not load
      allow(VzekcVerlosung::Geo).to receive(:parse_home_locations) do |value|
        value.scan(/geo:(-?[\d.]+),(-?[\d.]+)/).map { |lat, lng| { lat: lat.to_f, lng: lng.to_f } }
      end
      donation.update_columns(
        latitude: 49.59,
        longitude: 8.65,
        geocoded_postcode: donation.postcode,
      )
      picker1.custom_fields["Geoinformation"] = "geo:52.52,13.40?z=12 geo:49.49,8.47?z=12"
      picker1.save_custom_fields
      Fabricate(:pickup_offer, donation: donation, user: picker1)
      Fabricate(:pickup_offer, donation: donation, user: picker2)

      sign_in(facilitator)
      get "/vzekc-verlosung/donations/#{donation.id}/pickup-offers.json"

      distances = response.parsed_body["offers"].to_h { |o| [o["user"]["id"], o["distance_km"]] }
      expect(distances[picker1.id]).to be_within(0.5).of(17.4)
      expect(distances[picker2.id]).to be_nil
    end
  end

  describe "#assign" do
    it "posts a response authored by the facilitator naming the picker" do
      offer = Fabricate(:pickup_offer, donation: donation, user: picker1)

      sign_in(facilitator)
      expect {
        put "/vzekc-verlosung/pickup-offers/#{offer.id}/assign.json",
            params: {
              contact_info: "Bitte den Spender unter 0123456789 anrufen",
            }
      }.to change { topic.posts.count }.by(1)

      expect(response.status).to eq(204)
      post = topic.posts.order(:post_number).last
      expect(post.user_id).to eq(facilitator.id)
      expect(post.raw).to include("@#{picker1.username}")
    end

    context "when the choice diverges from the lowest-balance rule" do
      before do
        previous = Fabricate(:donation, creator_user_id: facilitator.id)
        Fabricate(:pickup_offer, donation: previous, user: picker1, state: "picked_up")
        Fabricate(:pickup_offer, donation: donation, user: picker1)
        Fabricate(:pickup_offer, donation: donation, user: picker2)
      end

      it "rejects assignment without an explanation" do
        offer = donation.pickup_offers.find_by(user_id: picker1.id)

        sign_in(facilitator)
        put "/vzekc-verlosung/pickup-offers/#{offer.id}/assign.json",
            params: {
              contact_info: "Bitte den Spender unter 0123456789 anrufen",
            }

        expect(response.status).to eq(422)
        donation.reload
        expect(donation.state).to eq("open")
      end

      it "includes the explanation in the post when provided" do
        offer = donation.pickup_offers.find_by(user_id: picker1.id)

        sign_in(facilitator)
        put "/vzekc-verlosung/pickup-offers/#{offer.id}/assign.json",
            params: {
              contact_info: "Bitte den Spender unter 0123456789 anrufen",
              explanation: "picker1 wohnt nebenan",
            }

        expect(response.status).to eq(204)
        post = topic.posts.order(:post_number).last
        expect(post.user_id).to eq(facilitator.id)
        expect(post.raw).to include("picker1 wohnt nebenan")
      end
    end
  end

  describe "#auto_assign" do
    it "assigns to the picker with the lowest balance and posts a response" do
      previous = Fabricate(:donation, creator_user_id: facilitator.id)
      Fabricate(:pickup_offer, donation: previous, user: picker2, state: "picked_up")
      Fabricate(:pickup_offer, donation: donation, user: picker1)
      Fabricate(:pickup_offer, donation: donation, user: picker2)

      sign_in(facilitator)
      put "/vzekc-verlosung/donations/#{donation.id}/auto-assign.json",
          params: {
            contact_info: "Bitte den Spender unter 0123456789 anrufen",
          }

      expect(response.status).to eq(204)
      donation.reload
      expect(donation.state).to eq("assigned")
      assigned = donation.pickup_offers.find_by(state: "assigned")
      expect(assigned.user_id).to eq(picker1.id)
      post = topic.posts.order(:post_number).last
      expect(post.user_id).to eq(Discourse.system_user.id)
      expect(post.raw).to include("@#{picker1.username}")
    end

    it "requires contact information" do
      Fabricate(:pickup_offer, donation: donation, user: picker1)

      sign_in(facilitator)
      put "/vzekc-verlosung/donations/#{donation.id}/auto-assign.json", params: { contact_info: "" }

      expect(response.status).to eq(422)
      donation.reload
      expect(donation.state).to eq("open")
    end

    it "forbids users who do not manage the donation" do
      Fabricate(:pickup_offer, donation: donation, user: picker1)

      sign_in(picker2)
      put "/vzekc-verlosung/donations/#{donation.id}/auto-assign.json",
          params: {
            contact_info: "Some contact information here",
          }

      expect(response.status).to eq(403)
    end

    it "rejects assignment when the donation is not open" do
      donation.update!(state: "assigned")
      Fabricate(:pickup_offer, donation: donation, user: picker1)

      sign_in(facilitator)
      put "/vzekc-verlosung/donations/#{donation.id}/auto-assign.json",
          params: {
            contact_info: "Some contact information here",
          }

      expect(response.status).to eq(422)
    end

    it "rejects auto-assignment when there are no pending offers" do
      sign_in(facilitator)
      put "/vzekc-verlosung/donations/#{donation.id}/auto-assign.json",
          params: {
            contact_info: "Some contact information here",
          }

      expect(response.status).to eq(422)
    end
  end
end
