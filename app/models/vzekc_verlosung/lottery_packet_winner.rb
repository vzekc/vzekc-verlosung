# frozen_string_literal: true

module VzekcVerlosung
  class LotteryPacketWinner < ActiveRecord::Base
    self.table_name = "vzekc_verlosung_lottery_packet_winners"

    # Fulfillment state constants
    FULFILLMENT_STATES = %w[won shipped received completed unclaimed].freeze

    # Winners may pause Erhaltungsbericht reminders until this long after
    # receiving the packet; past that point reminders go out weekly and can no
    # longer be paused.
    REPORT_REMINDER_SILENCE_PERIOD = 6.months

    # SQL for the user drawn as winner: the giver of the first transfer, or the
    # current winner of a packet that was never passed on.
    DRAWN_WINNER_USER_ID_SQL = <<~SQL
      COALESCE(
        (
          SELECT transfers.from_user_id
          FROM vzekc_verlosung_packet_transfers transfers
          WHERE transfers.lottery_packet_winner_id = vzekc_verlosung_lottery_packet_winners.id
          ORDER BY transfers.id
          LIMIT 1
        ),
        vzekc_verlosung_lottery_packet_winners.winner_user_id
      )
    SQL

    # Associations
    belongs_to :lottery_packet, class_name: "VzekcVerlosung::LotteryPacket"
    belongs_to :winner, class_name: "User", foreign_key: :winner_user_id
    belongs_to :erhaltungsbericht_topic,
               class_name: "Topic",
               foreign_key: :erhaltungsbericht_topic_id,
               optional: true
    belongs_to :winner_pm_topic,
               class_name: "Topic",
               foreign_key: :winner_pm_topic_id,
               optional: true
    # Lotteries in which the winner raffles the packet off again; deleted topics
    # do not count
    has_many :relotteries,
             -> { joins(:topic) },
             class_name: "VzekcVerlosung::Lottery",
             foreign_key: :source_winner_id
    has_many :packet_transfers,
             -> { order(:id) },
             class_name: "VzekcVerlosung::PacketTransfer",
             dependent: :destroy

    # Validations
    validates :lottery_packet_id, presence: true
    validates :winner_user_id, presence: true
    validates :instance_number,
              presence: true,
              numericality: {
                only_integer: true,
                greater_than: 0,
              }
    validates :instance_number, uniqueness: { scope: :lottery_packet_id }
    validates :winner_user_id,
              uniqueness: {
                scope: :lottery_packet_id,
                message: "can only win one instance per packet",
              }
    validates :fulfillment_state, presence: true, inclusion: { in: FULFILLMENT_STATES }
    validate :instance_number_within_quantity

    # Scopes
    scope :ordered, -> { order(:instance_number) }
    # State-based scopes (use these for business logic decisions)
    scope :shipped, -> { where(fulfillment_state: %w[shipped received completed]) }
    scope :unshipped, -> { where(fulfillment_state: "won") }
    scope :collected, -> { where(fulfillment_state: %w[received completed]) }
    scope :uncollected, -> { where(fulfillment_state: %w[won shipped]) }
    scope :with_report, -> { where.not(erhaltungsbericht_topic_id: nil) }
    scope :without_report, -> { where(erhaltungsbericht_topic_id: nil) }
    scope :requiring_report,
          -> do
            joins(:lottery_packet).where(
              vzekc_verlosung_lottery_packets: {
                erhaltungsbericht_required: true,
              },
            )
          end
    scope :won, -> { where(fulfillment_state: "won") }
    scope :fulfillment_shipped, -> { where(fulfillment_state: "shipped") }
    scope :received, -> { where(fulfillment_state: "received") }
    scope :completed, -> { where(fulfillment_state: "completed") }
    scope :unclaimed, -> { where(fulfillment_state: "unclaimed") }
    scope :pending_fulfillment, -> { where.not(fulfillment_state: %w[completed unclaimed]) }

    # Fulfillment state helpers
    def won?
      fulfillment_state == "won"
    end

    def fulfillment_shipped?
      fulfillment_state == "shipped"
    end

    def received?
      fulfillment_state == "received"
    end

    def fulfillment_completed?
      fulfillment_state == "completed"
    end

    def unclaimed?
      fulfillment_state == "unclaimed"
    end

    # State-based helpers (use these for business logic decisions)
    def shipped?
      %w[shipped received completed].include?(fulfillment_state)
    end

    def collected?
      %w[received completed].include?(fulfillment_state)
    end

    def has_report?
      erhaltungsbericht_topic_id.present?
    end

    # Latest point in time Erhaltungsbericht reminders can be paused until.
    #
    # @returns [ActiveSupport::TimeWithZone, nil] nil before the packet was received
    def report_reminder_silence_deadline
      collected_at && collected_at + REPORT_REMINDER_SILENCE_PERIOD
    end

    # @returns [Boolean] whether the winner can still pause Erhaltungsbericht reminders
    def can_silence_report_reminders?(now = Time.zone.now)
      collected? && !has_report? && lottery_packet.erhaltungsbericht_required &&
        report_reminder_silence_deadline.present? && now < report_reminder_silence_deadline
    end

    # @returns [Boolean] whether Erhaltungsbericht reminders are currently paused
    def report_reminders_silenced?(now = Time.zone.now)
      report_reminders_silenced_until.present? && now < report_reminders_silenced_until
    end

    # State transition methods
    def mark_shipped!(timestamp = Time.zone.now, tracking_info: nil)
      update!(shipped_at: timestamp, tracking_info: tracking_info, fulfillment_state: "shipped")
    end

    def mark_collected!(timestamp = Time.zone.now)
      new_state = lottery_packet.erhaltungsbericht_required ? "received" : "completed"
      update!(collected_at: timestamp, fulfillment_state: new_state)
    end

    def mark_handed_over!(timestamp = Time.zone.now)
      new_state = lottery_packet.erhaltungsbericht_required ? "received" : "completed"
      update!(shipped_at: timestamp, collected_at: timestamp, fulfillment_state: new_state)
    end

    def link_report!(topic)
      update!(erhaltungsbericht_topic_id: topic.id, fulfillment_state: "completed")
    end

    # Pauses Erhaltungsbericht reminders until the end of the silence period.
    def silence_report_reminders!
      update!(report_reminders_silenced_until: report_reminder_silence_deadline)
    end

    def resume_report_reminders!
      update!(report_reminders_silenced_until: nil)
    end

    def mark_complete!
      update!(fulfillment_state: "completed")
    end

    def mark_unclaimed!(timestamp = Time.zone.now)
      update!(unclaimed_at: timestamp, fulfillment_state: "unclaimed")
    end

    # Passes the packet on to another member, who takes over collection and the
    # Erhaltungsbericht. The drawing results keep the drawn winner.
    #
    # @param user [User] the new winner
    # @param by [User] the lottery owner
    # @param reason [String]
    # @raise [ActiveRecord::RecordInvalid] when the packet is already on its way
    #   or the user has already won another instance of it
    def transfer_to!(user, by:, reason:)
      with_lock do
        unless won?
          errors.add(:fulfillment_state, "must be won")
          raise ActiveRecord::RecordInvalid.new(self)
        end

        packet_transfers.create!(
          from_user_id: winner_user_id,
          to_user: user,
          transferred_by: by,
          reason: reason,
        )
        update!(winner: user, winner_pm_topic_id: nil)
      end
    end

    # @returns [Boolean] whether the winner can raffle the packet off again: they
    #   received it and no other lottery for it is running
    def can_relottery?
      collected? && !lottery_packet.abholerpaket && !relottery_running?
    end

    def relottery_running?
      relotteries.any?(&:active?)
    end

    # @returns [VzekcVerlosung::Lottery, nil] the latest lottery for the packet
    def relottery
      relotteries.max_by(&:id)
    end

    # Puts the Erhaltungsbericht back on the winner after the packet's new
    # lottery ended without handing it to anyone. It stays with the new winner
    # when another lottery for the packet found one or is still running.
    def reopen_after_relottery!
      return if has_report?
      return if relotteries.reload.any? { |lottery| !lottery.no_participants? }
      update!(
        fulfillment_state: lottery_packet.erhaltungsbericht_required ? "received" : "completed",
      )
    end

    # @returns [String, nil]
    def relottery_url
      relottery&.topic&.relative_url
    end

    # @returns [String, nil] username of the drawn winner of a passed-on packet
    def transferred_from_username
      drawn_winner = packet_transfers.first&.from_user
      drawn_winner.username if drawn_winner && drawn_winner.id != winner_user_id
    end

    private

    def instance_number_within_quantity
      return unless lottery_packet

      if instance_number > lottery_packet.quantity
        errors.add(:instance_number, "exceeds packet quantity")
      end
    end
  end
end

# == Schema Information
#
# Table name: vzekc_verlosung_lottery_packet_winners
#
#  id                              :bigint           not null, primary key
#  collected_at                    :datetime
#  fulfillment_state               :string           default("won"), not null
#  instance_number                 :integer          not null
#  note                            :text
#  report_reminders_silenced_until :datetime
#  shipped_at                      :datetime
#  tracking_info                   :text
#  unclaimed_at                    :datetime
#  won_at                          :datetime
#  created_at                      :datetime         not null
#  updated_at                      :datetime         not null
#  erhaltungsbericht_topic_id      :bigint
#  lottery_packet_id               :bigint           not null
#  winner_pm_topic_id              :bigint
#  winner_user_id                  :bigint           not null
#
# Indexes
#
#  idx_lottery_packet_winners_on_fulfillment_state  (fulfillment_state)
#  idx_lottery_packet_winners_on_packet_id          (lottery_packet_id)
#  idx_lottery_packet_winners_on_user_id            (winner_user_id)
#  idx_lottery_packet_winners_unique_instance       (lottery_packet_id,instance_number) UNIQUE
#  idx_lottery_packet_winners_unique_user           (lottery_packet_id,winner_user_id) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (erhaltungsbericht_topic_id => topics.id) ON DELETE => nullify
#  fk_rails_...  (lottery_packet_id => vzekc_verlosung_lottery_packets.id) ON DELETE => cascade
#  fk_rails_...  (winner_pm_topic_id => topics.id) ON DELETE => nullify
#  fk_rails_...  (winner_user_id => users.id) ON DELETE => cascade
#
