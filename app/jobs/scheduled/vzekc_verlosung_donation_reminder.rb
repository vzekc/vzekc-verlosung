# frozen_string_literal: true

module Jobs
  # Scheduled job for the messages to facilitators of open donation offers
  #
  # - A day after publication, the facilitator is asked to select a picker if
  #   anybody has offered to pick the donation up. Later offers trigger the
  #   message when they are made (PickupOffersController#create).
  # - A week after publication, the facilitator of an offer without any pickup
  #   offer is advised to close it and gets a suggested text for the donor. This
  #   message is sent at the configured hour.
  class VzekcVerlosungDonationReminder < ::Jobs::Scheduled
    every 1.hour

    def execute(args)
      return unless SiteSetting.vzekc_verlosung_enabled

      VzekcVerlosung::Donation
        .needs_picker_selection_reminder
        .includes(:topic, :facilitator)
        .find_each(&:remind_picker_selection!)

      # Only run at configured hour (server local time)
      return unless Time.zone.now.hour == (SiteSetting.vzekc_verlosung_reminder_hour || 7)

      VzekcVerlosung::Donation
        .needs_no_picker_reminder
        .includes(:topic, :facilitator)
        .find_each do |donation|
          next unless donation.topic && donation.facilitator

          donation.update_column(:last_reminded_at, Time.zone.now)

          VzekcVerlosung::NotificationService.notify(
            :donation_reminder,
            recipient: donation.facilitator,
            context: {
              donation: donation,
            },
          )
        end
    end
  end
end
