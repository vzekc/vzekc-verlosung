# frozen_string_literal: true

class AddCoordinatesToDonations < ActiveRecord::Migration[7.2]
  def change
    add_column :vzekc_verlosung_donations, :latitude, :float
    add_column :vzekc_verlosung_donations, :longitude, :float
    add_column :vzekc_verlosung_donations, :geocoded_postcode, :string
  end
end
