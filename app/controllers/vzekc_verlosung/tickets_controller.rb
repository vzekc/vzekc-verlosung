# frozen_string_literal: true

module VzekcVerlosung
  # Controller for handling lottery ticket draws and returns
  class TicketsController < ::ApplicationController
    requires_plugin VzekcVerlosung::PLUGIN_NAME

    include VzekcVerlosung::RequiresLotteryParticipant
    skip_before_action :ensure_lottery_participant, only: :erhaltungsbericht_page

    before_action :ensure_logged_in, except: [:erhaltungsbericht_page]

    # GET /erhaltungsbericht-schreiben/:post_id
    #
    # Serves the Discourse app shell so the Ember route can open the prefilled
    # Erhaltungsbericht composer on the client side. Needed because the link in
    # the reminder PM triggers a full page load.
    def erhaltungsbericht_page
      render html: "", layout: true
    end

    # POST /vzekc_verlosung/tickets
    # Creates a lottery ticket for the current user and post
    def create
      post = Post.find_by(id: params[:post_id])
      return render_json_error("Post not found", status: :not_found) unless post

      topic = post.topic
      lottery = Lottery.find_by(topic_id: topic.id)
      return render_json_error("Not a lottery topic", status: :not_found) unless lottery

      # Check if lottery is active (not draft, not finished)
      unless lottery.active?
        return render_json_error("Lottery is not active", status: :unprocessable_entity)
      end

      # Check if lottery has ended
      if lottery.ends_at && lottery.ends_at <= Time.zone.now
        return render_json_error("Lottery has ended", status: :unprocessable_entity)
      end

      # Prevent drawing tickets for Abholerpaket (packet 0)
      packet = LotteryPacket.find_by(post_id: post.id)
      if packet&.abholerpaket?
        return(
          render_json_error(
            "Cannot draw tickets for the Abholerpaket",
            status: :unprocessable_entity,
          )
        )
      end

      ticket = VzekcVerlosung::LotteryTicket.new(post_id: post.id, user_id: current_user.id)

      if ticket.save
        # Auto-watch the lottery topic so user gets notifications for updates
        TopicUser.change(
          current_user.id,
          topic.id,
          notification_level: TopicUser.notification_levels[:watching],
          notifications_reason_id: TopicUser.notification_reasons[:user_interacted],
        )

        # Notify the lottery creator that a ticket was drawn
        begin
          notify_ticket_bought(topic, post, current_user)
        rescue => e
          Rails.logger.error "notify_ticket_bought failed: #{e.class}: #{e.message}"
        end

        render json: success_json.merge(ticket_packet_status_response(post.id))
      else
        render json: failed_json.merge(errors: ticket.errors.full_messages),
               status: :unprocessable_entity
      end
    end

    # DELETE /vzekc_verlosung/tickets/:post_id
    # Removes the lottery ticket for the current user and post
    def destroy
      ticket =
        VzekcVerlosung::LotteryTicket.find_by(post_id: params[:post_id], user_id: current_user.id)
      return render_json_error("Ticket not found", status: :not_found) unless ticket

      post = Post.find_by(id: params[:post_id])
      if post
        topic = post.topic
        lottery = Lottery.find_by(topic_id: topic.id)

        if lottery
          # Check if lottery is active (not draft, not finished)
          unless lottery.active?
            return render_json_error("Lottery is not active", status: :unprocessable_entity)
          end

          # Check if lottery has ended
          if lottery.ends_at && lottery.ends_at <= Time.zone.now
            return render_json_error("Lottery has ended", status: :unprocessable_entity)
          end
        end
      end

      ticket.destroy

      # Notify the lottery creator that a ticket was returned
      begin
        notify_ticket_returned(post.topic, post, current_user) if post
      rescue => e
        Rails.logger.error "notify_ticket_returned failed: #{e.class}: #{e.message}"
      end

      render json: success_json.merge(ticket_packet_status_response(params[:post_id]))
    end

    # GET /vzekc_verlosung/tickets/packet-status/:post_id
    # Returns whether the current user has a ticket for a lottery packet post, total count, and list of users
    def packet_status
      render json: ticket_packet_status_response(params[:post_id])
    end

    # POST /vzekc_verlosung/packets/:post_id/mark-collected
    #
    # Marks a packet as collected by the winner or lottery owner
    #
    # @param post_id [Integer] Post ID of the packet
    # @param instance_number [Integer] Optional instance number (for lottery owner marking specific winner)
    #
    # @return [JSON] Updated packet status
    def mark_collected
      post = Post.find_by(id: params[:post_id])
      return render_json_error("Post not found", status: :not_found) unless post

      packet = LotteryPacket.includes(:lottery_packet_winners).find_by(post_id: post.id)
      return render_json_error("Not a lottery packet", status: :bad_request) unless packet

      topic = post.topic
      return render_json_error("Topic not found", status: :not_found) unless topic

      lottery = packet.lottery
      return render_json_error("Lottery not found", status: :not_found) unless lottery

      # Check if lottery is finished and drawn
      unless lottery.finished? && lottery.drawn?
        return(
          render_json_error(
            "Lottery must be finished and drawn before marking packets as collected",
            status: :unprocessable_entity,
          )
        )
      end

      is_lottery_owner = topic.user_id == current_user.id

      # Find the winner entry to mark
      winner_entry =
        if params[:instance_number].present? && is_lottery_owner
          # Lottery owner can mark any specific instance
          packet.lottery_packet_winners.find do |w|
            w.instance_number == params[:instance_number].to_i
          end
        else
          # Regular winner can only mark their own entry
          packet.lottery_packet_winners.find { |w| w.winner_user_id == current_user.id }
        end

      # Check if winner entry exists
      unless winner_entry
        if is_lottery_owner && params[:instance_number].present?
          return(
            render_json_error(
              "Winner entry not found for instance #{params[:instance_number]}",
              status: :not_found,
            )
          )
        else
          return(
            render_json_error("Only a winner can mark a packet as collected", status: :forbidden)
          )
        end
      end

      # Check if already collected
      if winner_entry.collected?
        return(
          render_json_error("Packet already marked as collected", status: :unprocessable_entity)
        )
      end

      # Mark as collected
      winner_entry.mark_collected!

      # Return updated packet status
      render json: ticket_packet_status_response(post, current_user)
    end

    # POST /vzekc_verlosung/packets/:post_id/mark-shipped
    #
    # Marks a packet as shipped by the lottery owner
    # Sends a PM to the winner with optional tracking info
    #
    # @param post_id [Integer] Post ID of the packet
    # @param instance_number [Integer] Instance number of the winner entry to mark
    # @param tracking_info [String] Optional tracking information
    #
    # @return [JSON] Updated packet status
    def mark_shipped
      post = Post.find_by(id: params[:post_id])
      return render_json_error("Post not found", status: :not_found) unless post

      packet = LotteryPacket.includes(:lottery_packet_winners).find_by(post_id: post.id)
      return render_json_error("Not a lottery packet", status: :bad_request) unless packet

      topic = post.topic
      return render_json_error("Topic not found", status: :not_found) unless topic

      lottery = packet.lottery
      return render_json_error("Lottery not found", status: :not_found) unless lottery

      # Check if lottery is finished and drawn
      unless lottery.finished? && lottery.drawn?
        return(
          render_json_error(
            "Lottery must be finished and drawn before marking packets as shipped",
            status: :unprocessable_entity,
          )
        )
      end

      # Only lottery owner can mark as shipped
      unless topic.user_id == current_user.id
        return(
          render_json_error(
            "Only the lottery owner can mark packets as shipped",
            status: :forbidden,
          )
        )
      end

      # Find the winner entry by instance number
      instance_number = params[:instance_number].to_i
      winner_entry = packet.lottery_packet_winners.find { |w| w.instance_number == instance_number }

      unless winner_entry
        return(
          render_json_error(
            "Winner entry not found for instance #{instance_number}",
            status: :not_found,
          )
        )
      end

      # Check if already shipped
      if winner_entry.shipped?
        return(render_json_error("Packet already marked as shipped", status: :unprocessable_entity))
      end

      tracking_info = params[:tracking_info].presence

      # Mark as shipped with tracking info
      winner_entry.mark_shipped!(Time.zone.now, tracking_info: tracking_info)

      # Send PM to winner
      send_shipped_notification_pm(
        winner: winner_entry.winner,
        sender: current_user,
        packet: packet,
        lottery_topic: topic,
        tracking_info: tracking_info,
      )

      # Return updated packet status
      render json: ticket_packet_status_response(post, current_user)
    end

    # POST /vzekc_verlosung/packets/:post_id/mark-handed-over
    #
    # Marks a packet as handed over by the lottery owner
    # This sets both shipped_at and collected_at (no need for winner to confirm)
    #
    # @param post_id [Integer] Post ID of the packet
    # @param instance_number [Integer] Instance number of the winner entry to mark
    #
    # @return [JSON] Updated packet status
    def mark_handed_over
      post = Post.find_by(id: params[:post_id])
      return render_json_error("Post not found", status: :not_found) unless post

      packet = LotteryPacket.includes(:lottery_packet_winners).find_by(post_id: post.id)
      return render_json_error("Not a lottery packet", status: :bad_request) unless packet

      topic = post.topic
      return render_json_error("Topic not found", status: :not_found) unless topic

      lottery = packet.lottery
      return render_json_error("Lottery not found", status: :not_found) unless lottery

      # Check if lottery is finished and drawn
      unless lottery.finished? && lottery.drawn?
        return(
          render_json_error(
            "Lottery must be finished and drawn before marking packets as handed over",
            status: :unprocessable_entity,
          )
        )
      end

      # Only lottery owner can mark as handed over
      unless topic.user_id == current_user.id
        return(
          render_json_error(
            "Only the lottery owner can mark packets as handed over",
            status: :forbidden,
          )
        )
      end

      # Find the winner entry by instance number
      instance_number = params[:instance_number].to_i
      winner_entry = packet.lottery_packet_winners.find { |w| w.instance_number == instance_number }

      unless winner_entry
        return(
          render_json_error(
            "Winner entry not found for instance #{instance_number}",
            status: :not_found,
          )
        )
      end

      # Check if already collected (handed over implies collected)
      if winner_entry.collected?
        return(
          render_json_error("Packet already marked as collected", status: :unprocessable_entity)
        )
      end

      # Mark as handed over (sets both shipped_at and collected_at)
      winner_entry.mark_handed_over!

      # Return updated packet status
      render json: ticket_packet_status_response(post, current_user)
    end

    # POST /vzekc_verlosung/packets/:post_id/mark-unclaimed
    #
    # Marks a packet winner as unclaimed by the lottery owner.
    # Only allowed 4 weeks after the lottery was drawn.
    #
    # @param post_id [Integer] Post ID of the packet
    # @param instance_number [Integer] Instance number of the winner entry to mark
    #
    # @return [JSON] Updated packet status
    def mark_unclaimed
      post = Post.find_by(id: params[:post_id])
      return render_json_error("Post not found", status: :not_found) unless post

      packet = LotteryPacket.includes(:lottery_packet_winners).find_by(post_id: post.id)
      return render_json_error("Not a lottery packet", status: :bad_request) unless packet

      topic = post.topic
      return render_json_error("Topic not found", status: :not_found) unless topic

      lottery = packet.lottery
      return render_json_error("Lottery not found", status: :not_found) unless lottery

      # Check if lottery is finished and drawn
      unless lottery.finished? && lottery.drawn?
        return(
          render_json_error(
            "Lottery must be finished and drawn before marking packets as unclaimed",
            status: :unprocessable_entity,
          )
        )
      end

      # Only lottery owner can mark as unclaimed
      unless topic.user_id == current_user.id
        return(
          render_json_error(
            "Only the lottery owner can mark packets as unclaimed",
            status: :forbidden,
          )
        )
      end

      # Check 4-week eligibility
      unless lottery.drawn_at && lottery.drawn_at <= 4.weeks.ago
        return(
          render_json_error(
            I18n.t("js.vzekc_verlosung.unclaimed.not_eligible_yet"),
            status: :unprocessable_entity,
          )
        )
      end

      # Find the winner entry by instance number
      instance_number = params[:instance_number].to_i
      winner_entry = packet.lottery_packet_winners.find { |w| w.instance_number == instance_number }

      unless winner_entry
        return(
          render_json_error(
            "Winner entry not found for instance #{instance_number}",
            status: :not_found,
          )
        )
      end

      # Can only mark as unclaimed if in "won" or "shipped" state
      if %w[won shipped].exclude?(winner_entry.fulfillment_state)
        return(
          render_json_error(
            "Can only mark as unclaimed when in 'won' or 'shipped' state",
            status: :unprocessable_entity,
          )
        )
      end

      # Mark as unclaimed
      winner_entry.mark_unclaimed!

      # Notify the winner by replying to their existing PM
      notify_winner_unclaimed(
        winner_entry: winner_entry,
        packet: packet,
        lottery_topic: topic,
        sender: current_user,
      )

      # Return updated packet status
      render json: ticket_packet_status_response(post, current_user)
    end

    # POST /vzekc_verlosung/packets/:post_id/transfer
    #
    # Passes a won packet on to another member. The new winner takes over
    # collection and the Erhaltungsbericht; both users are informed by PM.
    #
    # @param post_id [Integer] Post ID of the packet
    # @param instance_number [Integer] Instance number of the winner entry
    # @param username [String] The member receiving the packet
    # @param reason [String] Why the packet is passed on
    #
    # @return [JSON] Updated packet status
    def transfer
      packet = LotteryPacket.includes(post: :topic).find_by(post_id: params[:post_id])
      topic = packet&.post&.topic
      return render_transfer_error(:not_found, status: :not_found) unless topic
      unless topic.user_id == current_user.id
        return render_transfer_error(:not_owner, status: :forbidden)
      end
      unless packet.lottery.finished? && packet.lottery.drawn? && !packet.abholerpaket
        return render_transfer_error(:not_transferable)
      end

      winner_entry =
        packet.lottery_packet_winners.find_by(instance_number: params[:instance_number].to_i)
      return render_transfer_error(:not_found, status: :not_found) unless winner_entry
      return render_transfer_error(:not_transferable) unless winner_entry.won?

      reason = params[:reason].to_s.strip
      return render_transfer_error(:reason_missing) if reason.blank?
      if reason.length > PacketTransfer::MAX_REASON_LENGTH
        return render_transfer_error(:reason_too_long, count: PacketTransfer::MAX_REASON_LENGTH)
      end

      recipient = User.find_by_username(params[:username].to_s)
      unless recipient && Guardian.new(recipient).can_participate_in_lotteries? &&
               !recipient.suspended?
        return render_transfer_error(:recipient_not_allowed)
      end
      if packet.lottery_packet_winners.exists?(winner_user_id: recipient.id)
        return render_transfer_error(:recipient_already_winner)
      end

      previous_winner = winner_entry.winner
      begin
        winner_entry.transfer_to!(recipient, by: current_user, reason: reason)
      rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique
        return render_transfer_error(:not_transferable)
      end

      notify_packet_transferred(
        winner_entry: winner_entry,
        packet: packet,
        lottery_topic: topic,
        previous_winner: previous_winner,
        reason: reason,
      )

      render json: ticket_packet_status_response(packet.post, current_user)
    end

    # GET /vzekc_verlosung/packets/:post_id/relottery-draft
    #
    # Returns the content to prefill the lottery form with when the current user
    # raffles off a packet they won.
    #
    # @param post_id [Integer] Post ID of the won packet
    #
    # @return [JSON] Title, text and origin of the packet
    def relottery_draft
      packet = LotteryPacket.includes(post: :topic).find_by(post_id: params[:post_id])
      post = packet&.post
      winner_entry = own_winner_entry(packet) if post&.topic && guardian.can_see?(post)
      unless winner_entry&.can_relottery?
        return(
          render_json_error(
            I18n.t("vzekc_verlosung.errors.relottery_not_possible"),
            status: :unprocessable_entity,
          )
        )
      end

      topic = post.topic
      origin =
        I18n.t(
          "vzekc_verlosung.relottery_origin",
          lottery_title: topic.title.gsub(/[\[\]]/) { |bracket| "\\#{bracket}" },
          lottery_url: "#{Discourse.base_url}#{topic.relative_url}",
        )
      render json: {
               post_id: post.id,
               title: packet.title,
               raw: "#{origin}\n\n#{TitleExtractor.strip_title(post.raw)}",
               lottery_title: topic.title,
               lottery_url: topic.relative_url,
               erhaltungsbericht_required: packet.erhaltungsbericht_required,
             }
    end

    # GET /vzekc_verlosung/packets/:post_id/erhaltungsbericht-draft
    #
    # Returns the data needed to open a prefilled Erhaltungsbericht composer for
    # the current user's win on a packet. Backs the direct link in the
    # Erhaltungsbericht reminder PM.
    #
    # @param post_id [Integer] Post ID of the packet
    #
    # @return [JSON] Composer payload, or the URL of the report already written
    def erhaltungsbericht_draft
      post = Post.find_by(id: params[:post_id])
      unless post
        return(
          render_json_error(
            I18n.t("vzekc_verlosung.errors.erhaltungsbericht_not_a_packet"),
            status: :not_found,
          )
        )
      end

      packet =
        LotteryPacket.includes(lottery_packet_winners: :erhaltungsbericht_topic).find_by(
          post_id: post.id,
        )
      unless packet
        return(
          render_json_error(
            I18n.t("vzekc_verlosung.errors.erhaltungsbericht_not_a_packet"),
            status: :bad_request,
          )
        )
      end

      winner_entry = own_winner_entry(packet)
      unless winner_entry
        return(
          render_json_error(
            I18n.t("vzekc_verlosung.errors.erhaltungsbericht_not_winner"),
            status: :forbidden,
          )
        )
      end

      if winner_entry.erhaltungsbericht_topic.present?
        return(
          render json:
                   success_json.merge(
                     existing_topic_url: winner_entry.erhaltungsbericht_topic.relative_url,
                   )
        )
      end

      unless winner_entry.collected?
        return(
          render_json_error(
            I18n.t("vzekc_verlosung.errors.erhaltungsbericht_not_collected"),
            status: :unprocessable_entity,
          )
        )
      end

      category_id = SiteSetting.vzekc_verlosung_erhaltungsberichte_category_id
      unless category_id.present? && Category.exists?(id: category_id)
        return(
          render_json_error(
            I18n.t("vzekc_verlosung.errors.erhaltungsbericht_category_missing"),
            status: :unprocessable_entity,
          )
        )
      end

      render json:
               success_json.merge(
                 category_id: category_id.to_i,
                 title: erhaltungsbericht_topic_title(packet, post),
                 template: SiteSetting.vzekc_verlosung_erhaltungsbericht_template,
                 packet_post_id: post.id,
                 packet_topic_id: post.topic_id,
                 packet_title: packet.title,
                 lottery_title: post.topic.title,
                 instance_number: winner_entry.instance_number,
                 packet_url: "#{post.topic.relative_url}/#{post.post_number}",
               )
    end

    # POST /vzekc_verlosung/packets/:post_id/create-erhaltungsbericht
    #
    # Creates an Erhaltungsbericht topic for a collected packet
    #
    # @param post_id [Integer] Post ID of the packet
    #
    # @return [JSON] Created topic URL
    def create_erhaltungsbericht
      post = Post.find_by(id: params[:post_id])
      return render_json_error("Post not found", status: :not_found) unless post

      # Find the lottery packet
      packet =
        LotteryPacket.includes(lottery_packet_winners: :erhaltungsbericht_topic).find_by(
          post_id: post.id,
        )
      return render_json_error("Not a lottery packet", status: :bad_request) unless packet

      # Find the current user's winner entry
      winner_entry = own_winner_entry(packet)

      # Check if user is a winner
      unless winner_entry
        return(
          render_json_error("Only a winner can create an Erhaltungsbericht", status: :forbidden)
        )
      end

      # Check if packet was collected by this user
      unless winner_entry.collected?
        return(
          render_json_error("Packet not yet marked as collected", status: :unprocessable_entity)
        )
      end

      # Check if Erhaltungsbericht already exists (and still exists)
      if winner_entry.erhaltungsbericht_topic_id.present?
        if winner_entry.erhaltungsbericht_topic.present?
          return(
            render_json_error("Erhaltungsbericht already created", status: :unprocessable_entity)
          )
        else
          # Topic was deleted, clear the field to allow creating a new one
          winner_entry.update!(erhaltungsbericht_topic_id: nil)
        end
      end

      # Get category for Erhaltungsberichte
      category_id = SiteSetting.vzekc_verlosung_erhaltungsberichte_category_id
      unless category_id.present? && Category.exists?(id: category_id)
        return(
          render_json_error(
            "Erhaltungsberichte category not configured",
            status: :unprocessable_entity,
          )
        )
      end

      topic_title = erhaltungsbericht_topic_title(packet, post)

      # Get template (no placeholder replacement needed - links are stored as custom fields)
      template = SiteSetting.vzekc_verlosung_erhaltungsbericht_template

      # Create the topic
      begin
        topic_creator =
          PostCreator.new(
            current_user,
            title: topic_title,
            raw: template,
            category: category_id,
            skip_validations: false,
          )

        result = topic_creator.create

        if topic_creator.errors.present?
          return(
            render_json_error(
              topic_creator.errors.full_messages.join(", "),
              status: :unprocessable_entity,
            )
          )
        end

        # Store the reference on the winner entry
        winner_entry.link_report!(result.topic)

        # Also store reverse reference on the erhaltungsbericht topic (for backward compatibility)
        result.topic.custom_fields["packet_post_id"] = post.id
        result.topic.custom_fields["packet_topic_id"] = post.topic_id
        result.topic.save_custom_fields

        render json: success_json.merge(topic_url: result.topic.relative_url)
      rescue => e
        render_json_error(
          "Failed to create Erhaltungsbericht: #{e.message}",
          status: :internal_server_error,
        )
      end
    end

    # PUT /vzekc_verlosung/packets/:post_id/note
    #
    # Updates the owner note for a specific winner instance of a lottery packet
    # Only the lottery owner can update notes
    #
    # @param post_id [Integer] Post ID of the packet
    # @param instance_number [Integer] Instance number of the winner entry
    # @param note [String] Note text (can be blank to clear)
    #
    # @return [JSON] Updated note and instance number
    def update_note
      post = Post.find_by(id: params[:post_id])
      return render_json_error("Post not found", status: :not_found) unless post

      packet = LotteryPacket.find_by(post_id: post.id)
      return render_json_error("Not a lottery packet", status: :bad_request) unless packet

      topic = post.topic
      return render_json_error("Topic not found", status: :not_found) unless topic

      unless topic.user_id == current_user.id
        return(
          render_json_error("Only the lottery owner can update packet notes", status: :forbidden)
        )
      end

      instance_number = params[:instance_number].presence&.to_i
      unless instance_number
        return render_json_error("instance_number is required", status: :bad_request)
      end

      winner_entry = packet.lottery_packet_winners.find_by(instance_number: instance_number)
      unless winner_entry
        return(
          render_json_error(
            "Winner entry not found for instance #{instance_number}",
            status: :not_found,
          )
        )
      end

      winner_entry.update!(note: params[:note].presence)
      render json:
               success_json.merge(
                 note: winner_entry.note,
                 instance_number: winner_entry.instance_number,
               )
    end

    # PUT /vzekc_verlosung/packets/:post_id/toggle-notifications
    #
    # Toggles the notifications_silenced flag for a lottery packet
    # Only available after the lottery has been drawn and only for the lottery owner
    #
    # @param post_id [Integer] Post ID of the packet
    #
    # @return [JSON] Updated notifications_silenced status
    def toggle_notifications
      post = Post.find_by(id: params[:post_id])
      return render_json_error("Post not found", status: :not_found) unless post

      packet = LotteryPacket.find_by(post_id: post.id)
      return render_json_error("Not a lottery packet", status: :bad_request) unless packet

      topic = post.topic
      return render_json_error("Topic not found", status: :not_found) unless topic

      lottery = Lottery.find_by(topic_id: topic.id)
      if lottery&.drawn_at.blank?
        return render_json_error("Lottery has not been drawn yet", status: :bad_request)
      end

      unless topic.user_id == current_user.id
        return(
          render_json_error(
            "Only the lottery owner can toggle packet notifications",
            status: :forbidden,
          )
        )
      end

      packet.update!(notifications_silenced: !packet.notifications_silenced)
      render json: success_json.merge(notifications_silenced: packet.notifications_silenced)
    end

    # GET /vzekc_verlosung/packets/:post_id/erhaltungsbericht-reminders
    #
    # Returns the Erhaltungsbericht reminder state of the current user's win on
    # a packet. Backs the pause link in the reminder PM.
    #
    # @param post_id [Integer] Post ID of the packet
    #
    # @return [JSON] Reminder state
    def erhaltungsbericht_reminders
      packet, winner_entry = find_own_win_for_reminders
      return unless winner_entry

      render json: success_json.merge(report_reminders_json(packet, winner_entry))
    end

    # PUT /vzekc_verlosung/packets/:post_id/erhaltungsbericht-reminders
    #
    # Pauses or resumes Erhaltungsbericht reminders for the current user's win.
    # Reminders can be paused until six months after the packet was received.
    #
    # @param post_id [Integer] Post ID of the packet
    # @param silenced [Boolean] true pauses, false resumes the reminders
    #
    # @return [JSON] Updated reminder state
    def update_erhaltungsbericht_reminders
      packet, winner_entry = find_own_win_for_reminders
      return unless winner_entry

      if ActiveModel::Type::Boolean.new.cast(params[:silenced])
        unless winner_entry.can_silence_report_reminders?
          return(
            render_json_error(
              I18n.t("vzekc_verlosung.errors.erhaltungsbericht_reminders_cannot_silence"),
              status: :unprocessable_entity,
            )
          )
        end
        winner_entry.silence_report_reminders!
      else
        winner_entry.resume_report_reminders!
      end

      render json: success_json.merge(report_reminders_json(packet, winner_entry))
    end

    # PUT /vzekc_verlosung/packets/:post_id/erhaltungsbericht-required
    #
    # Sets the erhaltungsbericht_required flag on a lottery packet.
    # Only available before the lottery has been drawn and only for the lottery owner.
    #
    # @param post_id [Integer] Post ID of the packet
    # @param required [Boolean] New value for the flag
    #
    # @return [JSON] Updated erhaltungsbericht_required status
    def set_erhaltungsbericht_required
      post = Post.find_by(id: params[:post_id])
      return render_json_error("Post not found", status: :not_found) unless post

      packet = LotteryPacket.find_by(post_id: post.id)
      return render_json_error("Not a lottery packet", status: :bad_request) unless packet

      topic = post.topic
      return render_json_error("Topic not found", status: :not_found) unless topic

      lottery = packet.lottery
      return render_json_error("Lottery not found", status: :not_found) unless lottery

      if lottery.drawn_at.present?
        return(
          render_json_error(
            "Cannot change Erhaltungsbericht requirement after the lottery has been drawn",
            status: :unprocessable_entity,
          )
        )
      end

      unless topic.user_id == current_user.id
        return(
          render_json_error(
            "Only the lottery owner can change the Erhaltungsbericht requirement",
            status: :forbidden,
          )
        )
      end

      if params[:required].nil?
        return render_json_error("required parameter is required", status: :bad_request)
      end

      required = ActiveModel::Type::Boolean.new.cast(params[:required])
      packet.update!(erhaltungsbericht_required: required)

      render json: success_json.merge(erhaltungsbericht_required: packet.erhaltungsbericht_required)
    end

    private

    # The current user's winner entry on a packet. A user wins at most one
    # instance of a packet, so this is unambiguous.
    #
    # @param packet [LotteryPacket]
    # @returns [LotteryPacketWinner, nil]
    def own_winner_entry(packet)
      packet.lottery_packet_winners.find { |w| w.winner_user_id == current_user.id }
    end

    # Looks up the packet and the current user's win on it, rendering an error
    # when either is missing.
    #
    # @returns [Array(LotteryPacket, LotteryPacketWinner), nil]
    def find_own_win_for_reminders
      packet =
        LotteryPacket.includes(:lottery_packet_winners, post: :topic).find_by(
          post_id: params[:post_id],
        )
      unless packet&.post&.topic
        render_json_error(
          I18n.t("vzekc_verlosung.errors.erhaltungsbericht_not_a_packet"),
          status: :not_found,
        )
        return
      end

      winner_entry = own_winner_entry(packet)
      unless winner_entry
        render_json_error(
          I18n.t("vzekc_verlosung.errors.erhaltungsbericht_not_winner"),
          status: :forbidden,
        )
        return
      end

      [packet, winner_entry]
    end

    # @param packet [LotteryPacket]
    # @param winner_entry [LotteryPacketWinner]
    # @returns [Hash] Erhaltungsbericht reminder state of a win
    def report_reminders_json(packet, winner_entry)
      post = packet.post
      {
        packet_title: packet.title,
        lottery_title: post.topic.title,
        packet_url: "#{post.topic.relative_url}/#{post.post_number}",
        has_report: winner_entry.has_report?,
        silenced_until:
          (
            if winner_entry.report_reminders_silenced?
              winner_entry.report_reminders_silenced_until
            else
              nil
            end
          ),
        silence_deadline: winner_entry.report_reminder_silence_deadline,
        can_silence: winner_entry.can_silence_report_reminders?,
      }
    end

    # Title for the Erhaltungsbericht topic: "<packet title> aus <lottery title>".
    # A single packet carries the lottery title itself, so that title stands alone.
    #
    # @param packet [LotteryPacket]
    # @param post [Post] the post backing the packet
    # @returns [String]
    def erhaltungsbericht_topic_title(packet, post)
      lottery_title = post.topic.title
      return lottery_title if packet.single_packet_mode?

      "#{packet.title} aus #{lottery_title}"
    end

    def ticket_packet_status_response(post_or_id, user = nil)
      user ||= current_user
      post = post_or_id.is_a?(Post) ? post_or_id : Post.find_by(id: post_or_id)
      return {} unless post

      has_ticket = VzekcVerlosung::LotteryTicket.exists?(post_id: post.id, user_id: user.id)

      tickets = VzekcVerlosung::LotteryTicket.where(post_id: post.id).includes(:user)
      ticket_count = tickets.count

      users =
        tickets.map do |ticket|
          {
            id: ticket.user.id,
            username: ticket.user.username,
            name: ticket.user.name,
            avatar_template: ticket.user.avatar_template,
          }
        end

      # Get packet with winners
      packet =
        LotteryPacket.includes(
          lottery_packet_winners: [
            :winner,
            :erhaltungsbericht_topic,
            { packet_transfers: :from_user, relotteries: :topic },
          ],
        ).find_by(post_id: post.id)

      topic = post.topic

      # Build winners array
      winners =
        packet&.lottery_packet_winners&.ordered&.map do |lpw|
          winner_data = {
            instance_number: lpw.instance_number,
            id: lpw.winner.id,
            username: lpw.winner.username,
            name: lpw.winner.name,
            avatar_template: lpw.winner.avatar_template,
            transferred_from: lpw.transferred_from_username,
            relottery_url: lpw.relottery_url,
            relottery_running: lpw.relottery_running?,
          }

          # Include erhaltungsbericht_topic_id if exists
          if lpw.erhaltungsbericht_topic_id && lpw.erhaltungsbericht_topic
            winner_data[:erhaltungsbericht_topic_id] = lpw.erhaltungsbericht_topic_id
          end

          # Include fulfillment state and timestamps for lottery owner or this winner
          is_this_winner = user && user.id == lpw.winner_user_id
          is_authorized = topic&.user_id == user&.id || is_this_winner
          winner_data[:fulfillment_state] = lpw.fulfillment_state if is_authorized
          winner_data[:shipped_at] = lpw.shipped_at if is_authorized && lpw.shipped_at
          winner_data[:collected_at] = lpw.collected_at if is_authorized && lpw.collected_at
          winner_data[:unclaimed_at] = lpw.unclaimed_at if is_authorized && lpw.unclaimed_at

          winner_data
        end || []

      {
        has_ticket: has_ticket,
        ticket_count: ticket_count,
        quantity: packet&.quantity || 1,
        users: users,
        winners: winners,
      }
    end

    def render_transfer_error(key, status: :unprocessable_entity, **args)
      render_json_error(I18n.t("vzekc_verlosung.errors.transfer.#{key}", **args), status: status)
    end

    # Informs both users about a transfer. The PM to the new winner becomes the
    # packet's winner PM. The lottery owner gets no PM from themselves.
    def notify_packet_transferred(winner_entry:, packet:, lottery_topic:, previous_winner:, reason:)
      context = {
        packet: packet,
        lottery_topic: lottery_topic,
        sender: current_user,
        previous_winner: previous_winner,
        new_winner: winner_entry.winner,
        reason: reason,
      }

      if winner_entry.winner != current_user
        service =
          NotificationService.notify_and_return(
            :packet_transfer_received,
            recipient: winner_entry.winner,
            context: context,
          )
        winner_entry.update!(winner_pm_topic_id: service.pm_post.topic_id) if service.pm_post
      end

      if previous_winner != current_user
        NotificationService.notify(
          :packet_transfer_given,
          recipient: previous_winner,
          context: context,
        )
      end
    end

    # Reply to the winner's existing PM when a packet is marked as unclaimed
    def notify_winner_unclaimed(winner_entry:, packet:, lottery_topic:, sender:)
      pm_topic_id = winner_entry.winner_pm_topic_id
      return unless pm_topic_id

      pm_topic = Topic.find_by(id: pm_topic_id)
      return unless pm_topic

      packet_title = packet.title || "Paket ##{packet.ordinal}"

      body =
        I18n.t(
          "vzekc_verlosung.notifications.packet_unclaimed.body",
          locale: winner_entry.winner.effective_locale,
          username: winner_entry.winner.username,
          sender_username: sender.username,
          packet_title: packet_title,
          lottery_title: lottery_topic.title,
          lottery_url: "#{Discourse.base_url}#{lottery_topic.relative_url}",
        )

      PostCreator.create!(sender, topic_id: pm_topic.id, raw: body, skip_validations: true)
    rescue => e
      Rails.logger.error("Failed to notify winner about unclaimed packet: #{e.message}")
    end

    # Send PM to winner when packet is marked as shipped
    def send_shipped_notification_pm(winner:, sender:, packet:, lottery_topic:, tracking_info:)
      NotificationService.notify(
        :packet_shipped,
        recipient: winner,
        context: {
          packet: packet,
          lottery_topic: lottery_topic,
          sender: sender,
          tracking_info: tracking_info,
        },
      )
    end

    # Notify the lottery creator that a ticket was drawn
    def notify_ticket_bought(topic, post, buyer)
      return if topic.user_id == buyer.id # Don't notify if creator drew their own ticket

      creator = User.find_by(id: topic.user_id)
      return unless creator

      lottery = Lottery.find_by(topic_id: topic.id)
      packet = LotteryPacket.find_by(post_id: post.id)

      NotificationService.notify(
        :ticket_bought,
        recipient: creator,
        context: {
          topic: topic,
          post: post,
          buyer: buyer,
          lottery: lottery,
          packet: packet,
        },
      )
    end

    # Notify the lottery creator that a ticket was returned
    def notify_ticket_returned(topic, post, returner)
      return if topic.user_id == returner.id # Don't notify if creator returned their own ticket

      creator = User.find_by(id: topic.user_id)
      return unless creator

      lottery = Lottery.find_by(topic_id: topic.id)
      packet = LotteryPacket.find_by(post_id: post.id)

      NotificationService.notify(
        :ticket_returned,
        recipient: creator,
        context: {
          topic: topic,
          post: post,
          returner: returner,
          lottery: lottery,
          packet: packet,
        },
      )
    end
  end
end
