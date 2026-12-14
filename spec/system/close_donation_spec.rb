# frozen_string_literal: true

describe "Closing a donation without a picker" do
  fab!(:facilitator) { Fabricate(:user, trust_level: TrustLevel[2]) }
  fab!(:member, :user)
  fab!(:topic) { Fabricate(:post, user: facilitator).topic }
  fab!(:donation) do
    Fabricate(
      :donation,
      topic: topic,
      creator_user_id: facilitator.id,
      state: "open",
      published_at: 8.days.ago,
    )
  end

  before { SiteSetting.vzekc_verlosung_enabled = true }

  it "lets the facilitator close the offer after confirming" do
    sign_in(facilitator)
    visit(topic.url)

    find(".close-donation-button").click
    find(".dialog-footer .btn-primary").click

    expect(page).to have_css(
      ".donation-state",
      text: I18n.t("js.vzekc_verlosung.donation.state.closed_without_pickup"),
    )
    expect(page).to have_no_css(".close-donation-button")
    expect(donation.reload).to be_closed
  end

  it "hides the button from other members" do
    sign_in(member)
    visit(topic.url)

    expect(page).to have_css(".offer-pickup-button")
    expect(page).to have_no_css(".close-donation-button")
  end
end
