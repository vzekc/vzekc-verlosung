# frozen_string_literal: true

module VzekcVerlosung
  # A packet passed on from its winner to another member by the lottery owner.
  class PacketTransfer < ActiveRecord::Base
    self.table_name = "vzekc_verlosung_packet_transfers"

    MAX_REASON_LENGTH = 1000

    belongs_to :lottery_packet_winner, class_name: "VzekcVerlosung::LotteryPacketWinner"
    belongs_to :from_user, class_name: "User"
    belongs_to :to_user, class_name: "User"
    belongs_to :transferred_by, class_name: "User", foreign_key: :transferred_by_user_id

    validates :reason, presence: true, length: { maximum: MAX_REASON_LENGTH }
  end
end

# == Schema Information
#
# Table name: vzekc_verlosung_packet_transfers
#
#  id                       :bigint           not null, primary key
#  reason                   :text             not null
#  created_at               :datetime         not null
#  updated_at               :datetime         not null
#  from_user_id             :bigint           not null
#  lottery_packet_winner_id :bigint           not null
#  to_user_id               :bigint           not null
#  transferred_by_user_id   :bigint
#
# Indexes
#
#  idx_packet_transfers_on_winner_entry  (lottery_packet_winner_id)
#
# Foreign Keys
#
#  fk_rails_...  (from_user_id => users.id) ON DELETE => cascade
#  fk_rails_...  (lottery_packet_winner_id => vzekc_verlosung_lottery_packet_winners.id) ON DELETE => cascade
#  fk_rails_...  (to_user_id => users.id) ON DELETE => cascade
#  fk_rails_...  (transferred_by_user_id => users.id) ON DELETE => nullify
#
