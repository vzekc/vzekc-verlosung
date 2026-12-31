# frozen_string_literal: true

# Links a lottery to the win whose packet it raffles off again
class AddSourceWinnerToLotteries < ActiveRecord::Migration[7.2]
  def change
    add_column :vzekc_verlosung_lotteries, :source_winner_id, :bigint
    add_index :vzekc_verlosung_lotteries, :source_winner_id
    add_foreign_key :vzekc_verlosung_lotteries,
                    :vzekc_verlosung_lottery_packet_winners,
                    column: :source_winner_id,
                    on_delete: :nullify
  end
end
