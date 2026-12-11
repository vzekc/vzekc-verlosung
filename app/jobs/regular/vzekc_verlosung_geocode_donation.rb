# frozen_string_literal: true

module Jobs
  # Stores the coordinates of a donation's postcode. Runs one at a time to stay
  # within Nominatim's limit of one request per second.
  class VzekcVerlosungGeocodeDonation < ::Jobs::Base
    cluster_concurrency 1

    def execute(args)
      donation = VzekcVerlosung::Donation.find_by(id: args[:donation_id])
      return unless donation&.needs_geocoding?

      postcode = donation.postcode
      place = VzekcVerlosung::Geo.geocode(postcode)
      donation.update_columns(
        latitude: place&.dig(:lat),
        longitude: place&.dig(:lng),
        geocoded_postcode: postcode,
      )
    end
  end
end
