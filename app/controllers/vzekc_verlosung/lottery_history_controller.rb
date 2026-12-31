# frozen_string_literal: true

module VzekcVerlosung
  class LotteryHistoryController < ::ApplicationController
    requires_plugin VzekcVerlosung::PLUGIN_NAME

    include VzekcVerlosung::RequiresLotteryParticipant
    requires_login

    # Look-back periods for the statistics, selected with the `period` parameter.
    # Any other value covers all finished lotteries.
    PERIODS = { "3m" => 3.months, "6m" => 6.months, "1y" => 1.year }.freeze

    # A win counts as not collected once it has been waiting this long after the drawing
    UNCOLLECTED_AFTER = 6.weeks

    # GET /vzekc-verlosung/history/stats.json
    #
    # Returns aggregated statistics for the finished lotteries drawn in the selected period
    #
    # @return [JSON] {
    #   total_lotteries: Integer,
    #   total_packets: Integer,
    #   unique_participants: Integer,
    #   total_tickets: Integer,
    #   unique_winners: Integer
    # }
    def stats
      # Count winner entries from finished lotteries
      finished_winner_entries =
        LotteryPacketWinner.joins(lottery_packet: :lottery).merge(finished_lotteries)

      total_packets = finished_winner_entries.count

      # Count total tickets and unique participants from finished lotteries
      finished_packet_post_ids =
        LotteryPacket.joins(:lottery).merge(finished_lotteries).pluck(:post_id)
      tickets_query = LotteryTicket.where(post_id: finished_packet_post_ids)
      total_tickets = tickets_query.count
      unique_participants = tickets_query.distinct.count(:user_id)

      render json: {
               total_lotteries: finished_lotteries.joins(:topic).count,
               total_packets: total_packets,
               unique_participants: unique_participants,
               total_tickets: total_tickets,
               unique_winners: finished_winner_entries.distinct.count(:winner_user_id),
             }
    end

    # GET /vzekc-verlosung/history/leaderboard.json
    #
    # Returns user leaderboards for the finished lotteries drawn in the selected period
    #
    # @return [JSON] {
    #   lotteries: [{ user: {...}, count: Integer }],
    #   tickets: [{ user: {...}, count: Integer }],
    #   wins: [{ user: {...}, count: Integer }],
    #   luckiest: [{ user: {...}, luck: Float, wins: Integer, expected: Float }],
    #   unluckiest: [{ user: {...}, luck: Float, wins: Integer, expected: Float }],
    #   uncollected: [{ user: {...}, count: Integer }]
    # }
    def leaderboard
      luck_data = luck_rankings
      render json: {
               lotteries: top_lottery_creators(10),
               tickets: top_ticket_buyers(10),
               wins: top_winners(10),
               luckiest: luck_data[:luckiest],
               unluckiest: luck_data[:unluckiest],
               uncollected: top_uncollected(10),
             }
    end

    # GET /vzekc-verlosung/history/leaderboard/:kind/:username.json
    #
    # Returns the entries behind a user's number in a leaderboard, for the finished
    # lotteries drawn in the selected period. `kind` is lotteries, tickets, wins, or
    # uncollected.
    #
    # @return [JSON] {
    #   entries: [{
    #     title: String, url: String, date: String,
    #     lottery: { title: String, url: String } | nil,
    #     participants: Integer | nil, packets: Integer | nil, won: Boolean | nil,
    #     state: String | nil, days_waiting: Integer | nil, owner: String | nil
    #   }]
    # }
    def details
      user = User.find_by_username(params[:username])
      raise Discourse::NotFound unless user

      entries =
        case params[:kind]
        when "lotteries"
          lottery_details(user)
        when "tickets"
          ticket_details(user)
        when "wins"
          win_details(user)
        when "uncollected"
          uncollected_details(user)
        else
          raise Discourse::InvalidParameters.new(:kind)
        end

      render json: { entries: entries }
    end

    # GET /vzekc-verlosung/history/packets.json
    #
    # Returns packet leaderboard for the finished lotteries drawn in the selected period:
    # most popular and no tickets
    #
    # @return [JSON] {
    #   popular: [Array of packets with many tickets],
    #   no_tickets: [Array of packets with no tickets, newest first]
    # }
    def packets
      render json: { popular: popular_packets(10), no_tickets: packets_without_tickets(10) }
    end

    # GET /vzekc-verlosung/history/lotteries.json
    #
    # Returns finished lotteries grouped with their packets
    #
    # Query parameters:
    # - page: Page number for pagination (default: 1)
    # - per_page: Items per page (default: 20, max: 50)
    #
    # @return [JSON] {
    #   lotteries: [Array of lottery objects with packets]
    # }
    def lotteries
      page = [params[:page].to_i, 1].max
      per_page = [[params[:per_page].to_i, 20].max, 50].min

      lottery_query =
        Lottery
          .where(state: "finished")
          .joins(:topic)
          .includes(:lottery_packets, topic: %i[category user])
          .order("vzekc_verlosung_lotteries.ends_at DESC")
          .limit(per_page)
          .offset((page - 1) * per_page)

      render json: { lotteries: lottery_query.map { |lottery| build_lottery_response(lottery) } }
    end

    # GET /vzekc-verlosung/history.json
    #
    # Returns a flat list of all packets from finished lotteries
    #
    # Query parameters:
    # - search: Filter by lottery or packet title (case-insensitive)
    # - sort: Sort order (date_desc, date_asc, lottery_asc, lottery_desc)
    # - page: Page number for pagination (default: 1)
    # - per_page: Items per page (default: 50, max: 100)
    #
    # @return [JSON] {
    #   packets: [Array of packet objects with lottery info and winners]
    # }
    def index
      search = params[:search]
      sort = params[:sort] || "date_desc"
      page = [params[:page].to_i, 1].max
      per_page = [[params[:per_page].to_i, 50].max, 100].min

      # Build query for winner entries from finished lotteries
      entries_query =
        LotteryPacketWinner
          .joins(lottery_packet: [:post, { lottery: :topic }])
          .left_joins(:erhaltungsbericht_topic)
          .where(vzekc_verlosung_lotteries: { state: "finished" })
          .includes(
            :winner,
            :erhaltungsbericht_topic,
            { relotteries: :topic },
            lottery_packet: [:post, { lottery: { topic: %i[category user] } }],
          )

      # Apply search filter at SQL level
      if search.present?
        search_term = "%#{search.downcase}%"
        entries_query =
          entries_query.where(
            "LOWER(topics.title) LIKE ? OR LOWER(vzekc_verlosung_lottery_packets.title) LIKE ?",
            search_term,
            search_term,
          )
      end

      # Apply sorting at SQL level
      entries_query =
        case sort
        when "date_asc"
          entries_query.order("topics.created_at ASC")
        when "lottery_asc"
          entries_query.order("LOWER(topics.title) ASC, topics.created_at ASC")
        when "lottery_desc"
          entries_query.order("LOWER(topics.title) DESC, topics.created_at DESC")
        else # date_desc
          entries_query.order("topics.created_at DESC")
        end

      # Paginate
      entries_query = entries_query.limit(per_page).offset((page - 1) * per_page)

      # Build response
      all_entries = entries_query.map { |entry| build_packet_response(entry) }

      render json: { packets: all_entries }
    end

    private

    # Finished lotteries drawn in the period selected by the `period` parameter
    #
    # @return [ActiveRecord::Relation<Lottery>]
    def finished_lotteries
      scope = Lottery.finished
      duration = PERIODS[params[:period]]
      duration ? scope.where(drawn_at: duration.ago..) : scope
    end

    # Wins that have been neither collected nor shipped for longer than
    # UNCOLLECTED_AFTER. Abholerpakete and packets whose owner silenced the reminders
    # are left out.
    #
    # @return [ActiveRecord::Relation<LotteryPacketWinner>]
    def uncollected_wins
      LotteryPacketWinner
        .unshipped
        .joins(lottery_packet: :lottery)
        .merge(finished_lotteries)
        .where(
          vzekc_verlosung_lottery_packets: {
            abholerpaket: false,
            notifications_silenced: false,
          },
        )
        .where(
          "COALESCE(vzekc_verlosung_lottery_packet_winners.won_at, vzekc_verlosung_lotteries.drawn_at) < ?",
          UNCOLLECTED_AFTER.ago,
        )
    end

    # Lotteries the user ran, newest first
    #
    # @param user [User]
    # @return [Array<Hash>]
    def lottery_details(user)
      lotteries =
        finished_lotteries
          .joins(:topic)
          .where(topics: { user_id: user.id })
          .includes(:topic, lottery_packets: :lottery_tickets)
          .order(drawn_at: :desc)

      lotteries.map do |lottery|
        packets = lottery.lottery_packets.reject(&:abholerpaket)
        {
          title: lottery.topic.title,
          url: lottery.topic.relative_url,
          date: lottery.drawn_at,
          packets: packets.size,
          participants: packets.flat_map { |p| p.lottery_tickets.map(&:user_id) }.uniq.size,
        }
      end
    end

    # Packets the user drew a ticket for, newest first, with whether the user won them
    #
    # @param user [User]
    # @return [Array<Hash>]
    def ticket_details(user)
      packets =
        LotteryPacket
          .joins(:lottery)
          .merge(finished_lotteries)
          .where(post_id: LotteryTicket.where(user_id: user.id).select(:post_id))
          .includes(:post, :lottery_tickets, :lottery_packet_winners, lottery: :topic)
          .order("vzekc_verlosung_lotteries.drawn_at DESC, vzekc_verlosung_lottery_packets.ordinal")

      packets.map do |packet|
        packet_detail(packet).merge(
          date: packet.lottery.drawn_at,
          participants: packet.lottery_tickets.size,
          won: packet.lottery_packet_winners.any? { |w| w.winner_user_id == user.id },
        )
      end
    end

    # Packets the user won, newest first, with their fulfillment state
    #
    # @param user [User]
    # @return [Array<Hash>]
    def win_details(user)
      winner_entries =
        LotteryPacketWinner
          .joins(lottery_packet: :lottery)
          .merge(finished_lotteries)
          .where(winner_user_id: user.id)
          .includes(lottery_packet: [:post, :lottery_tickets, { lottery: :topic }])
          .order("vzekc_verlosung_lotteries.drawn_at DESC")

      winner_entries.map do |entry|
        packet = entry.lottery_packet
        packet_detail(packet).merge(
          date: entry.won_at || packet.lottery.drawn_at,
          participants: packet.abholerpaket ? nil : packet.lottery_tickets.size,
          state: entry.fulfillment_state,
        )
      end
    end

    # The user's uncollected wins, longest waiting first, with the lottery owner who
    # holds the packet
    #
    # @param user [User]
    # @return [Array<Hash>]
    def uncollected_details(user)
      winner_entries =
        uncollected_wins
          .where(winner_user_id: user.id)
          .includes(lottery_packet: [:post, { lottery: { topic: :user } }])
          .order("vzekc_verlosung_lotteries.drawn_at ASC")

      winner_entries.map do |entry|
        packet = entry.lottery_packet
        won_at = entry.won_at || packet.lottery.drawn_at
        packet_detail(packet).merge(
          date: won_at,
          days_waiting: ((Time.zone.now - won_at) / 1.day).floor,
          owner: packet.lottery.topic.user&.username,
        )
      end
    end

    # Title and links of a packet and its lottery
    #
    # @param packet [LotteryPacket]
    # @return [Hash]
    def packet_detail(packet)
      topic = packet.lottery.topic
      {
        title: packet.title,
        url: packet.post ? "#{topic.relative_url}/#{packet.post.post_number}" : topic.relative_url,
        lottery: {
          title: topic.title,
          url: topic.relative_url,
        },
      }
    end

    # Users with the most uncollected wins
    #
    # @param limit [Integer] Number of results to return
    # @return [Array<Hash>] Array of { user: {...}, count: Integer }
    def top_uncollected(limit)
      uncollected_counts =
        uncollected_wins.group(:winner_user_id).order("count_all DESC").limit(limit).count

      users_by_id = User.where(id: uncollected_counts.keys).index_by(&:id)

      uncollected_counts
        .map do |user_id, count|
          user = users_by_id[user_id]
          next unless user

          {
            user: {
              id: user.id,
              username: user.username,
              name: user.name,
              avatar_template: user.avatar_template,
            },
            count: count,
          }
        end
        .compact
    end

    # Build packet response data
    #
    # @param winner_entry [LotteryPacketWinner] The winner entry
    # @return [Hash] Packet data with lottery and winner info
    def build_packet_response(winner_entry)
      packet = winner_entry.lottery_packet
      topic = packet.lottery.topic
      post = packet.post
      winner = winner_entry.winner

      # Build title with instance number for multi-instance packets
      title =
        packet.quantity > 1 ? "#{packet.title} (##{winner_entry.instance_number})" : packet.title

      {
        # Packet info
        post_id: post.id,
        post_number: post.post_number,
        ordinal: packet.ordinal,
        title: title,
        quantity: packet.quantity,
        instance_number: winner_entry.instance_number,
        packet_url: "#{topic.relative_url}/#{post.post_number}",
        # Lottery info
        lottery_id: topic.id,
        lottery_title: topic.title,
        lottery_url: topic.relative_url,
        lottery_created_at: topic.created_at,
        lottery_drawn_at: packet.lottery.drawn_at,
        category: {
          id: topic.category&.id,
          name: topic.category&.name,
          slug: topic.category&.slug,
          color: topic.category&.color,
        },
        # Winner info
        winner: {
          id: winner.id,
          username: winner.username,
          name: winner.name,
          avatar_template: winner.avatar_template,
        },
        collected_at: winner_entry.collected_at,
        won_at: winner_entry.won_at,
        # Erhaltungsbericht info
        relottery_url: winner_entry.relottery_url,
        erhaltungsbericht_required: packet.erhaltungsbericht_required,
        erhaltungsbericht:
          if winner_entry.erhaltungsbericht_topic
            {
              topic_id: winner_entry.erhaltungsbericht_topic.id,
              title: winner_entry.erhaltungsbericht_topic.title,
              slug: winner_entry.erhaltungsbericht_topic.slug,
              url: winner_entry.erhaltungsbericht_topic.relative_url,
              created_at: winner_entry.erhaltungsbericht_topic.created_at,
            }
          else
            nil
          end,
      }
    end

    # Build lottery response with packets
    #
    # @param lottery [Lottery] The lottery
    # @return [Hash] Lottery data with packets
    def build_lottery_response(lottery)
      topic = lottery.topic
      packets_with_winners = lottery.lottery_packets.select { |p| p.has_winner? }.sort_by(&:ordinal)

      # Preload winner entries with users and erhaltungsbericht topics
      packet_ids = packets_with_winners.map(&:id)
      winner_entries =
        LotteryPacketWinner
          .where(lottery_packet_id: packet_ids)
          .includes(:winner, :erhaltungsbericht_topic)
          .group_by(&:lottery_packet_id)

      # Preload tickets with users for highlighting current user's participation
      packet_post_ids = packets_with_winners.map(&:post_id)
      tickets_by_post =
        LotteryTicket.where(post_id: packet_post_ids).includes(:user).group_by(&:post_id)

      # Count totals
      all_entries = winner_entries.values.flatten
      total_quantity = packets_with_winners.size
      collected_count = all_entries.count { |e| e.collected_at.present? }
      bericht_count = all_entries.count { |e| e.erhaltungsbericht_topic_id.present? }

      {
        id: lottery.id,
        topic_id: topic.id,
        title: topic.title,
        url: topic.relative_url,
        created_at: topic.created_at,
        ends_at: lottery.ends_at,
        drawn_at: lottery.drawn_at,
        participant_count: lottery.participant_count,
        packet_count: total_quantity,
        collected_count: collected_count,
        bericht_count: bericht_count,
        category: {
          id: topic.category&.id,
          name: topic.category&.name,
          slug: topic.category&.slug,
          color: topic.category&.color,
        },
        creator: {
          id: topic.user&.id,
          username: topic.user&.username,
          avatar_template: topic.user&.avatar_template,
        },
        packets:
          packets_with_winners.map do |packet|
            entries = winner_entries[packet.id] || []
            tickets = tickets_by_post[packet.post_id] || []
            {
              ordinal: packet.ordinal,
              title: packet.title,
              quantity: packet.quantity,
              url: "#{topic.relative_url}/#{packet.post.post_number}",
              winners:
                entries
                  .sort_by(&:instance_number)
                  .map do |entry|
                    {
                      instance_number: entry.instance_number,
                      id: entry.winner.id,
                      username: entry.winner.username,
                      avatar_template: entry.winner.avatar_template,
                      collected_at: entry.collected_at,
                      bericht_url: entry.erhaltungsbericht_topic&.relative_url,
                    }
                  end,
              erhaltungsbericht_required: packet.erhaltungsbericht_required,
              users:
                tickets.map { |ticket| { id: ticket.user.id, username: ticket.user.username } },
            }
          end,
      }
    end

    # Get top lottery creators by number of finished lotteries
    #
    # @param limit [Integer] Number of results to return
    # @return [Array<Hash>] Array of { user: {...}, count: Integer }
    def top_lottery_creators(limit)
      # Get topic creators for finished lotteries
      lottery_counts =
        finished_lotteries
          .joins(:topic)
          .group("topics.user_id")
          .order("count_all DESC")
          .limit(limit)
          .count

      user_ids = lottery_counts.keys
      users_by_id = User.where(id: user_ids).index_by(&:id)

      lottery_counts
        .map do |user_id, count|
          user = users_by_id[user_id]
          next unless user

          {
            user: {
              id: user.id,
              username: user.username,
              name: user.name,
              avatar_template: user.avatar_template,
            },
            count: count,
          }
        end
        .compact
    end

    # Get top winners by packet count
    #
    # @param limit [Integer] Number of results to return
    # @return [Array<Hash>] Array of { user: {...}, count: Integer }
    def top_winners(limit)
      winner_counts =
        LotteryPacketWinner
          .joins(lottery_packet: :lottery)
          .merge(finished_lotteries)
          .group(:winner_user_id)
          .order("count_all DESC")
          .limit(limit)
          .count

      user_ids = winner_counts.keys
      users_by_id = User.where(id: user_ids).index_by(&:id)

      winner_counts
        .map do |user_id, count|
          user = users_by_id[user_id]
          next unless user

          {
            user: {
              id: user.id,
              username: user.username,
              name: user.name,
              avatar_template: user.avatar_template,
            },
            count: count,
          }
        end
        .compact
    end

    # Get luck rankings for all participants
    #
    # @return [Hash] { luckiest: Array, unluckiest: Array }
    def luck_rankings
      # Get all finished winner entries
      finished_entries =
        LotteryPacketWinner
          .joins(lottery_packet: :lottery)
          .merge(finished_lotteries)
          .pluck(
            "vzekc_verlosung_lottery_packets.id",
            "vzekc_verlosung_lottery_packets.post_id",
            "vzekc_verlosung_lottery_packets.quantity",
            Arel.sql(LotteryPacketWinner::DRAWN_WINNER_USER_ID_SQL),
          )

      return { luckiest: [], unluckiest: [] } if finished_entries.empty?

      # Get unique post_ids
      post_ids = finished_entries.map { |_, post_id, _, _| post_id }.compact.uniq

      # Get ticket counts per packet
      ticket_counts_by_post = LotteryTicket.where(post_id: post_ids).group(:post_id).count

      # Get user ticket counts per packet
      user_tickets = LotteryTicket.where(post_id: post_ids).group(:post_id, :user_id).count

      # Calculate expected wins and actual wins per user
      user_stats =
        Hash.new { |h, k| h[k] = { expected: 0.0, wins: 0, packets_participated: Set.new } }

      finished_entries.each do |_packet_id, post_id, quantity, winner_user_id|
        total_tickets = ticket_counts_by_post[post_id] || 0
        next if total_tickets.zero?

        # Add expected wins for all participants in this packet (only count each packet once)
        user_tickets.each do |(p_id, user_id), count|
          next unless p_id == post_id
          next if user_stats[user_id][:packets_participated].include?(post_id)

          user_stats[user_id][:packets_participated].add(post_id)
          user_stats[user_id][:expected] += [quantity * count.to_f / total_tickets, count].min
        end

        # Add actual win for this instance
        user_stats[winner_user_id][:wins] += 1
      end

      # Calculate luck factor for all users
      all_rankings =
        user_stats.map do |user_id, stats|
          luck = stats[:wins] - stats[:expected]
          { user_id: user_id, luck: luck, wins: stats[:wins], expected: stats[:expected] }
        end

      # Split into luckiest (positive) and unluckiest (negative)
      luckiest = all_rankings.select { |e| e[:luck] > 0 }.sort_by { |e| -e[:luck] }.first(10)
      unluckiest = all_rankings.select { |e| e[:luck] < 0 }.sort_by { |e| e[:luck] }.first(10)

      # Load all users needed
      all_user_ids = (luckiest + unluckiest).map { |e| e[:user_id] }
      users_by_id = User.where(id: all_user_ids).index_by(&:id)

      {
        luckiest: format_luck_entries(luckiest, users_by_id),
        unluckiest: format_luck_entries(unluckiest, users_by_id),
      }
    end

    # Format luck entries with user data
    #
    # @param entries [Array] Raw luck entries
    # @param users_by_id [Hash] Users indexed by ID
    # @return [Array<Hash>] Formatted entries
    def format_luck_entries(entries, users_by_id)
      entries
        .map do |entry|
          user = users_by_id[entry[:user_id]]
          next unless user

          {
            user: {
              id: user.id,
              username: user.username,
              name: user.name,
              avatar_template: user.avatar_template,
            },
            luck: entry[:luck].round(1),
            wins: entry[:wins],
            expected: entry[:expected].round(1),
          }
        end
        .compact
    end

    # Get top erhaltungsbericht writers
    # Only counts packets where erhaltungsbericht_required is true
    #
    # @param limit [Integer] Number of results to return
    # @return [Array<Hash>] Array of { user: {...}, count: Integer }
    def top_bericht_writers(limit)
      bericht_counts =
        LotteryPacketWinner
          .joins(lottery_packet: :lottery)
          .merge(finished_lotteries)
          .where(vzekc_verlosung_lottery_packets: { erhaltungsbericht_required: true })
          .where.not(erhaltungsbericht_topic_id: nil)
          .group(:winner_user_id)
          .order("count_all DESC")
          .limit(limit)
          .count

      user_ids = bericht_counts.keys
      users_by_id = User.where(id: user_ids).index_by(&:id)

      bericht_counts
        .map do |user_id, count|
          user = users_by_id[user_id]
          next unless user

          {
            user: {
              id: user.id,
              username: user.username,
              name: user.name,
              avatar_template: user.avatar_template,
            },
            count: count,
          }
        end
        .compact
    end

    # Get top ticket participants by total tickets drawn across all finished lotteries
    #
    # @param limit [Integer] Number of results to return
    # @return [Array<Hash>] Array of { user: {...}, count: Integer }
    def top_ticket_buyers(limit)
      # Get post_ids from finished lotteries
      finished_packet_post_ids =
        LotteryPacket.joins(:lottery).merge(finished_lotteries).pluck(:post_id)

      ticket_counts =
        LotteryTicket
          .where(post_id: finished_packet_post_ids)
          .group(:user_id)
          .order("count_all DESC")
          .limit(limit)
          .count

      user_ids = ticket_counts.keys
      users_by_id = User.where(id: user_ids).index_by(&:id)

      ticket_counts
        .map do |user_id, count|
          user = users_by_id[user_id]
          next unless user

          {
            user: {
              id: user.id,
              username: user.username,
              name: user.name,
              avatar_template: user.avatar_template,
            },
            count: count,
          }
        end
        .compact
    end

    # Get packets with most tickets from finished lotteries
    #
    # @param limit [Integer] Number of results to return
    # @return [Array<Hash>] Array of packet data with ticket count
    def popular_packets(limit)
      # Get packets from finished lotteries
      finished_packet_post_ids =
        LotteryPacket.joins(:lottery).merge(finished_lotteries).pluck(:post_id).compact

      # Count tickets per post_id
      ticket_counts_by_post =
        LotteryTicket
          .where(post_id: finished_packet_post_ids)
          .group(:post_id)
          .order("count_all DESC")
          .limit(limit)
          .count

      post_ids = ticket_counts_by_post.keys
      packets_by_post_id =
        LotteryPacket
          .includes(:post, lottery: { topic: :category })
          .where(post_id: post_ids)
          .index_by(&:post_id)

      ticket_counts_by_post
        .map do |post_id, ticket_count|
          packet = packets_by_post_id[post_id]
          next unless packet&.lottery&.topic

          build_packet_leaderboard_entry(packet, ticket_count)
        end
        .compact
    end

    # Get packets with no tickets from finished lotteries, newest first
    # Excludes Abholerpakete since they never have tickets by design
    #
    # @param limit [Integer] Number of results to return
    # @return [Array<Hash>] Array of packet data
    def packets_without_tickets(limit)
      # Get post_ids that have tickets
      post_ids_with_tickets = LotteryTicket.distinct.pluck(:post_id)

      packets_without =
        LotteryPacket
          .joins(:post, lottery: :topic)
          .includes(lottery: { topic: :category })
          .merge(finished_lotteries)
          .where(abholerpaket: false)
          .where.not(post_id: post_ids_with_tickets)
          .order("topics.created_at DESC")
          .limit(limit)

      packets_without.map { |packet| build_packet_leaderboard_entry(packet, 0) }
    end

    # Build packet leaderboard entry
    #
    # @param packet [LotteryPacket] The packet
    # @param ticket_count [Integer] Number of tickets
    # @return [Hash] Packet data for leaderboard
    def build_packet_leaderboard_entry(packet, ticket_count)
      topic = packet.lottery.topic
      post = packet.post

      {
        id: packet.id,
        title: packet.title,
        ticket_count: ticket_count,
        url: "#{topic.relative_url}/#{post.post_number}",
        lottery: {
          id: topic.id,
          title: topic.title,
          url: topic.relative_url,
        },
        category: {
          id: topic.category&.id,
          name: topic.category&.name,
          color: topic.category&.color,
        },
      }
    end
  end
end
