# frozen_string_literal: true

require "net/http"

module VzekcVerlosung
  # Geocoding of donation places and distances to members' home locations.
  #
  # Home locations are the member map's "Geoinformation" user field, parsed
  # with the vzekc-map plugin's GeoParser.
  module Geo
    NOMINATIM_SEARCH_URL = "https://nominatim.openstreetmap.org/search"
    USER_AGENT = "VzekcVerlosung Discourse Plugin"
    EARTH_RADIUS_KM = 6371.0
    HOME_LOCATION_FIELD = "Geoinformation"

    # Looks up a place such as "69502 Hemsbach", with the same query the member
    # map uses, so both place the donation at the same point.
    #
    # @param query [String]
    # @return [Hash, nil] { lat:, lng: }, nil when the place is unknown
    # @raise [StandardError] when Nominatim cannot be reached
    def self.geocode(query)
      uri = URI(NOMINATIM_SEARCH_URL)
      uri.query =
        URI.encode_www_form(q: query, format: "json", limit: 1, viewbox: "-10,35,30,60", bounded: 0)

      request = Net::HTTP::Get.new(uri)
      request["User-Agent"] = USER_AGENT
      request["Accept-Language"] = "de,en"

      response =
        Net::HTTP.start(
          uri.hostname,
          uri.port,
          use_ssl: true,
          open_timeout: 5,
          read_timeout: 5,
        ) { |http| http.request(request) }
      raise "Nominatim returned HTTP #{response.code}" unless response.is_a?(Net::HTTPSuccess)

      item = JSON.parse(response.body).first
      item && { lat: item["lat"].to_f, lng: item["lon"].to_f }
    end

    # Great-circle distance in kilometers
    def self.distance_km(lat1, lng1, lat2, lng2)
      rad = Math::PI / 180
      dlat = (lat2 - lat1) * rad
      dlng = (lng2 - lng1) * rad
      a =
        (Math.sin(dlat / 2)**2) +
          (Math.cos(lat1 * rad) * Math.cos(lat2 * rad) * (Math.sin(dlng / 2)**2))
      2 * EARTH_RADIUS_KM * Math.asin(Math.sqrt(a))
    end

    # Distance from each user's nearest home location to a point
    #
    # @param user_ids [Array<Integer>]
    # @return [Hash{Integer => Float}] km by user id; users without home location are absent
    def self.home_distances_km(user_ids, lat, lng)
      return {} if lat.nil? || lng.nil?

      UserCustomField
        .where(user_id: user_ids, name: HOME_LOCATION_FIELD)
        .where.not(value: [nil, ""])
        .each_with_object({}) do |field, distances|
          km =
            parse_home_locations(field.value)
              .map { |home| distance_km(home[:lat], home[:lng], lat, lng) }
              .min
          distances[field.user_id] = [distances[field.user_id], km].compact.min if km
        end
    end

    # @param value [String] A "Geoinformation" user field value
    # @return [Array<Hash>] { lat:, lng:, ... } per location; empty without the vzekc-map plugin
    def self.parse_home_locations(value)
      defined?(::VzekcMap::GeoParser) ? ::VzekcMap::GeoParser.parse(value) : []
    end
  end
end
