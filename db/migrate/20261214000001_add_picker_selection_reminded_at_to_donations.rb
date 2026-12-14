# frozen_string_literal: true

class AddPickerSelectionRemindedAtToDonations < ActiveRecord::Migration[7.2]
  def change
    add_column :vzekc_verlosung_donations, :picker_selection_reminded_at, :datetime
  end
end
