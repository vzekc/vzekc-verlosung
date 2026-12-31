# frozen_string_literal: true

module VzekcVerlosung
  class Lottery < ActiveRecord::Base
    self.table_name = "vzekc_verlosung_lotteries"

    MIN_DURATION_DAYS = 7
    BOARD_MIN_DURATION_DAYS = 1
    MAX_DURATION_DAYS = 28

    # Shortest lottery duration the user may choose. Members of the board
    # group can always run short lotteries, everyone else during the short
    # lottery period configured in the site settings.
    #
    # @param user [User, nil] the lottery owner
    # @return [Integer] minimum duration in days
    def self.min_duration_days_for(user)
      return BOARD_MIN_DURATION_DAYS if short_lottery_period_active?

      group_name = SiteSetting.vzekc_verlosung_board_group_name
      if user && group_name.present? && user.groups.exists?(name: group_name)
        BOARD_MIN_DURATION_DAYS
      else
        MIN_DURATION_DAYS
      end
    end

    # Whether the current time lies within the short lottery period
    #
    # @return [Boolean]
    def self.short_lottery_period_active?
      starts_at = SiteSetting.vzekc_verlosung_short_lotteries_starts_at.presence
      ends_at = SiteSetting.vzekc_verlosung_short_lotteries_ends_at.presence
      return false unless starts_at && ends_at

      Time.zone.now.between?(Time.zone.parse(starts_at), Time.zone.parse(ends_at))
    end

    # Associations
    belongs_to :topic
    belongs_to :donation, class_name: "VzekcVerlosung::Donation", optional: true
    # The win whose packet this lottery raffles off again
    belongs_to :source_winner, class_name: "VzekcVerlosung::LotteryPacketWinner", optional: true
    has_many :lottery_packets, class_name: "VzekcVerlosung::LotteryPacket", dependent: :destroy
    has_many :lottery_tickets,
             class_name: "VzekcVerlosung::LotteryTicket",
             through: :lottery_packets,
             source: :lottery_tickets

    # Validations
    validates :topic_id, presence: true, uniqueness: true
    validates :state, presence: true, inclusion: { in: %w[active finished] }
    validates :drawing_mode, presence: true, inclusion: { in: %w[automatic manual] }
    validates :duration_days,
              numericality: {
                greater_than_or_equal_to: BOARD_MIN_DURATION_DAYS,
                less_than_or_equal_to: MAX_DURATION_DAYS,
              },
              allow_nil: true

    # Scopes
    scope :active, -> { where(state: "active") }
    scope :finished, -> { where(state: "finished") }
    scope :ending_soon, -> { active.where("ends_at <= ?", 1.day.from_now) }
    scope :ready_to_draw, -> { active.where("ends_at <= ?", Time.zone.now).where(drawn_at: nil) }

    # State helpers
    def active?
      state == "active"
    end

    def finished?
      state == "finished"
    end

    def drawn?
      drawn_at.present?
    end

    # Drawing mode helpers
    def automatic_drawing?
      drawing_mode == "automatic"
    end

    def manual_drawing?
      drawing_mode == "manual"
    end

    # True when the winners are drawn by the system as soon as the lottery ends.
    # Only automatic (RNG-based) drawings can run unattended.
    def auto_draws_on_end?
      auto_draw && automatic_drawing?
    end

    # Transition methods
    def finish!
      update!(state: "finished")
    end

    def mark_drawn!(results_data)
      update!(drawn_at: Time.zone.now, results: results_data)
    end

    # Query helpers
    def participants
      post_ids = lottery_packets.pluck(:post_id)
      user_ids = VzekcVerlosung::LotteryTicket.where(post_id: post_ids).distinct.pluck(:user_id)
      User.where(id: user_ids)
    end

    def participant_count
      post_ids = lottery_packets.pluck(:post_id)
      VzekcVerlosung::LotteryTicket.where(post_id: post_ids).distinct.count(:user_id)
    end

    # Check if any drawable packets (non-abholerpaket) have tickets
    #
    # @return [Boolean] true if at least one drawable packet has tickets
    def has_drawable_tickets?
      lottery_packets.where(abholerpaket: false).joins(:lottery_tickets).exists?
    end

    # Check if all required Erhaltungsberichte have been written
    # Uses explicit fulfillment_state instead of checking erhaltungsbericht_topic_id
    #
    # @return [Boolean]
    def all_required_reports_written?
      winners_requiring_reports =
        LotteryPacketWinner.joins(:lottery_packet).where(
          lottery_packet: {
            lottery_id: id,
            erhaltungsbericht_required: true,
          },
        )

      return true if winners_requiring_reports.empty?

      winners_requiring_reports.pending_fulfillment.empty?
    end

    # Returns the completion status for display in the UI
    # Used by topic_list_item serializer for the lottery-status-chip component
    #
    # @return [String] One of: 'active', 'ready_to_draw', 'no_tickets', 'drawn', 'finished'
    def completion_status
      return "active" if active? && !ended?
      return "ready_to_draw" if active? && ended? && !drawn?

      # Lottery has been drawn
      return "active" unless drawn?

      # Check if all packets had no tickets (no_participants scenario)
      drawable_packets = lottery_packets.where(abholerpaket: false)
      if drawable_packets.where(state: "no_tickets").count == drawable_packets.count
        return "no_tickets"
      end

      # Check if all fulfillments are complete
      all_required_reports_written? ? "finished" : "drawn"
    end

    # Check if lottery has ended (past end time)
    def ended?
      ends_at.present? && ends_at <= Time.zone.now
    end

    # Timestamp that seeds the drawing RNG: the moment the lottery was published.
    # Lotteries created before published_at was recorded derive it from the
    # deadline.
    #
    # @return [ActiveSupport::TimeWithZone]
    def drawing_timestamp
      return published_at if published_at
      return ends_at - (duration_days || 14).days if ends_at
      topic.created_at
    end

    # Move the deadline of an active lottery. The drawing seed stays fixed, so
    # the choice of deadline has no influence on the drawing result.
    #
    # @param new_ends_at [ActiveSupport::TimeWithZone]
    def change_end_date!(new_ends_at)
      update!(published_at: drawing_timestamp, ends_at: new_ends_at)
    end

    # Finish lottery without drawing (no participants)
    # Sets drawn_at and results to indicate no drawing was needed
    def finish_without_participants!
      update!(
        state: "finished",
        drawn_at: Time.zone.now,
        results: {
          no_participants: true,
          finished_at: Time.zone.now.iso8601,
        },
      )
      source_winner&.reopen_after_relottery!
    end

    # True when the lottery was auto-finished because nobody bought any tickets
    def no_participants?
      finished? && results.is_a?(Hash) && results["no_participants"] == true
    end

    # Reset a no-participants lottery back to active with a fresh deadline
    # so the owner can try again. Only valid when #no_participants? is true.
    # Non-abholerpaket packets are reset to pending; abholerpaket winners stay.
    def reset_to_active!(new_duration_days)
      new_ends_at = new_duration_days.days.from_now
      transaction do
        update!(
          state: "active",
          drawn_at: nil,
          results: nil,
          owner_reminders_silenced: false,
          duration_days: new_duration_days,
          published_at: Time.zone.now,
          ends_at: new_ends_at,
        )
        lottery_packets
          .where(abholerpaket: false)
          .where.not(state: "pending")
          .find_each { |p| p.update!(state: "pending") }
        source_winner&.mark_complete!
      end
      new_ends_at
    end
  end
end

# == Schema Information
#
# Table name: vzekc_verlosung_lotteries
#
#  id                       :bigint           not null, primary key
#  auto_draw                :boolean          default(FALSE), not null
#  drawing_mode             :string           default("automatic"), not null
#  drawn_at                 :datetime
#  duration_days            :integer
#  ends_at                  :datetime
#  owner_reminders_silenced :boolean          default(FALSE), not null
#  packet_mode              :string           default("mehrere"), not null
#  published_at             :datetime
#  results                  :jsonb
#  state                    :string           default("draft"), not null
#  created_at               :datetime         not null
#  updated_at               :datetime         not null
#  donation_id              :bigint
#  source_winner_id         :bigint
#  topic_id                 :bigint           not null
#
# Indexes
#
#  index_lotteries_on_state_and_ends_at                 (state,ends_at)
#  index_vzekc_verlosung_lotteries_on_donation_id       (donation_id) UNIQUE
#  index_vzekc_verlosung_lotteries_on_packet_mode       (packet_mode)
#  index_vzekc_verlosung_lotteries_on_source_winner_id  (source_winner_id)
#  index_vzekc_verlosung_lotteries_on_state             (state)
#  index_vzekc_verlosung_lotteries_on_topic_id          (topic_id) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (donation_id => vzekc_verlosung_donations.id) ON DELETE => nullify
#  fk_rails_...  (source_winner_id => vzekc_verlosung_lottery_packet_winners.id) ON DELETE => nullify
#  fk_rails_...  (topic_id => topics.id) ON DELETE => cascade
#
