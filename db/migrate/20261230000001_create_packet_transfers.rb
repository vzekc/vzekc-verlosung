# frozen_string_literal: true

# Records packets that a lottery owner passed on from one winner to another member
class CreatePacketTransfers < ActiveRecord::Migration[7.2]
  def change
    create_table :vzekc_verlosung_packet_transfers do |t|
      t.bigint :lottery_packet_winner_id, null: false
      t.bigint :from_user_id, null: false
      t.bigint :to_user_id, null: false
      t.bigint :transferred_by_user_id
      t.text :reason, null: false
      t.timestamps
    end

    add_index :vzekc_verlosung_packet_transfers,
              :lottery_packet_winner_id,
              name: "idx_packet_transfers_on_winner_entry"

    add_foreign_key :vzekc_verlosung_packet_transfers,
                    :vzekc_verlosung_lottery_packet_winners,
                    column: :lottery_packet_winner_id,
                    on_delete: :cascade
    add_foreign_key :vzekc_verlosung_packet_transfers,
                    :users,
                    column: :from_user_id,
                    on_delete: :cascade
    add_foreign_key :vzekc_verlosung_packet_transfers,
                    :users,
                    column: :to_user_id,
                    on_delete: :cascade
    add_foreign_key :vzekc_verlosung_packet_transfers,
                    :users,
                    column: :transferred_by_user_id,
                    on_delete: :nullify
  end
end
