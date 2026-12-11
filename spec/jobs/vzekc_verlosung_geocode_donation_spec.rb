# frozen_string_literal: true

RSpec.describe Jobs::VzekcVerlosungGeocodeDonation do
  fab!(:donation) { Fabricate(:donation, postcode: "69502 Hemsbach") }

  def stub_nominatim
    stub_request(:get, "https://nominatim.openstreetmap.org/search").with(
      query: hash_including(q: "69502 Hemsbach"),
    )
  end

  it "stores the coordinates of the postcode" do
    stub_nominatim.to_return(status: 200, body: [{ lat: "49.59", lon: "8.65" }].to_json)

    described_class.new.execute(donation_id: donation.id)

    donation.reload
    expect([donation.latitude, donation.longitude]).to eq([49.59, 8.65])
    expect(donation.needs_geocoding?).to eq(false)
  end

  it "records an unknown place so it is not looked up again" do
    stub_nominatim.to_return(status: 200, body: "[]")

    described_class.new.execute(donation_id: donation.id)

    donation.reload
    expect(donation.latitude).to be_nil
    expect(donation.needs_geocoding?).to eq(false)
  end

  it "raises when Nominatim fails so the job is retried" do
    stub_nominatim.to_return(status: 503)

    expect { described_class.new.execute(donation_id: donation.id) }.to raise_error(/503/)
    expect(donation.reload.needs_geocoding?).to eq(true)
  end
end
