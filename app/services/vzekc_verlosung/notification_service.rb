# frozen_string_literal: true

module VzekcVerlosung
  # Unified notification service that handles all notification sending AND logging automatically.
  # This ensures logging cannot be skipped when adding new notifications.
  #
  # Usage:
  #   NotificationService.notify(:lottery_won, recipient: user, context: { lottery: lottery })
  #   NotificationService.notify_batch(:lottery_drawn, recipients: users, context: { lottery: lottery })
  #
  class NotificationService
    # All notification types defined in one place
    NOTIFICATION_TYPES = {
      # In-app notifications (5)
      ticket_bought: {
        delivery: :in_app,
        discourse_type: :vzekc_verlosung_ticket_bought,
      },
      ticket_returned: {
        delivery: :in_app,
        discourse_type: :vzekc_verlosung_ticket_returned,
      },
      lottery_drawn: {
        delivery: :in_app,
        discourse_type: :vzekc_verlosung_drawn,
      },
      lottery_won: {
        delivery: :in_app,
        discourse_type: :vzekc_verlosung_won,
      },
      did_not_win: {
        delivery: :in_app,
        discourse_type: :vzekc_verlosung_did_not_win,
      },
      new_pickup_offer: {
        delivery: :in_app,
        discourse_type: :vzekc_verlosung_new_pickup_offer,
      },
      new_lottery_interest: {
        delivery: :in_app,
        discourse_type: :vzekc_verlosung_new_lottery_interest,
      },
      lottery_ended: {
        delivery: :pm,
        template: "notifications.lottery_ended",
      },
      lottery_auto_drawn: {
        delivery: :pm,
        template: "notifications.lottery_auto_drawn",
      },
      # PM notifications (12)
      winner_pm: {
        delivery: :pm,
        template: "winner_message",
      },
      packet_shipped: {
        delivery: :pm,
        template: "notifications.packet_shipped",
      },
      packet_transfer_received: {
        delivery: :pm,
        template: "notifications.packet_transfer_received",
      },
      packet_transfer_given: {
        delivery: :pm,
        template: "notifications.packet_transfer_given",
      },
      donation_assigned: {
        delivery: :pm,
        template: "notifications.donation_assigned",
      },
      draft_reminder: {
        delivery: :pm,
        template: "reminders.draft",
      },
      donation_select_picker: {
        delivery: :pm,
        template: "reminders.donation_select_picker",
      },
      donation_reminder: {
        delivery: :pm,
        template: "reminders.donation",
      },
      ending_tomorrow_reminder: {
        delivery: :pm,
        template: "reminders.ending_tomorrow",
      },
      ended_reminder: {
        delivery: :pm,
        template: "reminders.ended",
      },
      no_participants_reminder: {
        delivery: :pm,
        template: "reminders.no_participants",
      },
      donation_picked_up_reminder: {
        delivery: :pm,
        template: "reminders.donation_picked_up",
      },
      erhaltungsbericht_reminder: {
        delivery: :pm,
        template: "reminders.erhaltungsbericht",
      },
      uncollected_owner_reminder: {
        delivery: :pm,
        template: "reminders.uncollected_owner",
      },
      uncollected_winner_reminder: {
        delivery: :pm,
        template: "reminders.uncollected_winner",
      },
      merch_packet_ready: {
        delivery: :pm,
        template: "notifications.merch_packet_ready",
      },
      onsite_lottery_reminder: {
        delivery: :pm,
        template: "reminders.onsite_lottery",
      },
    }.freeze

    class << self
      # Send a single notification
      #
      # @param type [Symbol] Notification type from NOTIFICATION_TYPES
      # @param recipient [User] User to notify
      # @param context [Hash] Context data for building notification
      # @return [NotificationLog] The created log entry
      def notify(type, recipient:, context: {})
        new(type, recipient: recipient, context: context).deliver
      end

      # Send a single notification and return the service instance
      # (useful for accessing pm_post after delivery)
      #
      # @param type [Symbol] Notification type from NOTIFICATION_TYPES
      # @param recipient [User] User to notify
      # @param context [Hash] Context data for building notification
      # @return [NotificationService] The service instance
      def notify_and_return(type, recipient:, context: {})
        service = new(type, recipient: recipient, context: context)
        service.deliver
        service
      end

      # Send notifications to multiple recipients
      #
      # @param type [Symbol] Notification type from NOTIFICATION_TYPES
      # @param recipients [Array<User>] Users to notify
      # @param context [Hash] Context data for building notification
      # @return [Array<NotificationLog>] The created log entries
      def notify_batch(type, recipients:, context: {})
        recipients.filter_map { |recipient| notify(type, recipient: recipient, context: context) }
      end

      # Notify merch handlers that a merch packet is ready
      #
      # @param donation [Donation] The donation with a merch packet
      def notify_merch_handlers(donation:)
        group_name = SiteSetting.vzekc_verlosung_merch_handlers_group_name
        return if group_name.blank?

        group = Group.find_by(name: group_name)
        return unless group

        group.users.each do |user|
          notify(:merch_packet_ready, recipient: user, context: { donation: donation })
        end
      end

      # Send email to donor when merch packet is shipped
      #
      # @param email [String] Donor's email address
      # @param donor_name [String] Donor's name
      # @param tracking_info [String] Optional tracking information
      # @param donation [Donation] The associated donation
      def send_merch_packet_shipped_email(email:, donor_name:, tracking_info:, donation:)
        return if email.blank?

        subject = I18n.t("vzekc_verlosung.notifications.merch_packet_shipped.subject")

        body =
          if tracking_info.present?
            I18n.t(
              "vzekc_verlosung.notifications.merch_packet_shipped.body_with_tracking",
              donor_name: donor_name,
              tracking_info: tracking_info,
            )
          else
            I18n.t(
              "vzekc_verlosung.notifications.merch_packet_shipped.body",
              donor_name: donor_name,
            )
          end

        Email::Sender.new(
          build_merch_packet_email(email, subject, body),
          :vzekc_verlosung_merch_packet_shipped,
        ).send
      rescue => e
        Rails.logger.error("Failed to send merch packet shipped email: #{e.message}")
      end

      private

      def build_merch_packet_email(to_address, subject, body)
        message = Mail::Message.new
        message.to = to_address
        message.from = SiteSetting.notification_email
        message.subject = subject
        message.body = body
        message
      end
    end

    attr_reader :pm_post

    def initialize(type, recipient:, context: {})
      @type = type
      @recipient = recipient
      @context = context
      @config = NOTIFICATION_TYPES[type]

      raise ArgumentError, "Unknown notification type: #{type}" unless @config
    end

    def deliver
      return nil unless should_deliver?

      result = nil
      error_message = nil

      begin
        result =
          if @config[:delivery] == :in_app
            deliver_in_app
          else
            deliver_pm
          end

        # If result is nil, the notification data couldn't be built
        error_message = "Notification data could not be built" if result.nil?
      rescue => e
        error_message = "#{e.class}: #{e.message}"
        Rails.logger.error(
          "NotificationService error delivering #{@type} to user #{@recipient.id}: #{error_message}",
        )
      end

      log_notification(success: error_message.nil?, error_message: error_message)
    end

    private

    def should_deliver?
      return false unless @recipient
      return false unless MemberChecker.active_member?(@recipient)

      # Check packet-level notification silence for uncollected reminders
      if %i[uncollected_owner_reminder uncollected_winner_reminder].include?(@type)
        packet = @context[:packet]
        return false if packet&.notifications_silenced?
      end

      true
    end

    def deliver_in_app
      notification_data = build_in_app_data
      return nil unless notification_data

      Notification.consolidate_or_create!(
        notification_type: Notification.types[@config[:discourse_type]],
        user_id: @recipient.id,
        topic_id: notification_data[:topic_id],
        post_number: notification_data[:post_number] || 1,
        data: notification_data[:data].to_json,
      )
    end

    def deliver_pm
      pm_data = build_pm_data
      return nil unless pm_data

      # Reload sender to avoid stale class references in development mode
      sender = pm_data[:sender]
      sender = User.find(sender.id) if sender.is_a?(User)

      @pm_post =
        PostCreator.create!(
          sender,
          title: pm_data[:title],
          raw: pm_data[:body],
          archetype: Archetype.private_message,
          subtype: pm_data[:subtype] || TopicSubtype.system_message,
          target_usernames: @recipient.username,
          skip_validations: true,
        )
    end

    def build_in_app_data
      case @type
      when :ticket_bought
        build_ticket_bought_data
      when :ticket_returned
        build_ticket_returned_data
      when :lottery_drawn
        build_lottery_drawn_data
      when :lottery_won
        build_lottery_won_data
      when :did_not_win
        build_did_not_win_data
      when :new_pickup_offer
        build_new_pickup_offer_data
      when :new_lottery_interest
        build_new_lottery_interest_data
      end
    end

    def build_pm_data
      case @type
      when :winner_pm
        build_winner_pm_data
      when :packet_shipped
        build_packet_shipped_pm_data
      when :packet_transfer_received, :packet_transfer_given
        build_packet_transfer_pm_data
      when :donation_assigned
        build_donation_assigned_pm_data
      when :draft_reminder
        build_draft_reminder_pm_data
      when :donation_select_picker
        build_donation_select_picker_pm_data
      when :donation_reminder
        build_donation_reminder_pm_data
      when :ending_tomorrow_reminder
        build_ending_tomorrow_reminder_pm_data
      when :ended_reminder
        build_ended_reminder_pm_data
      when :no_participants_reminder
        build_no_participants_reminder_pm_data
      when :donation_picked_up_reminder
        build_donation_picked_up_reminder_pm_data
      when :erhaltungsbericht_reminder
        build_erhaltungsbericht_reminder_pm_data
      when :uncollected_owner_reminder
        build_uncollected_owner_reminder_pm_data
      when :uncollected_winner_reminder
        build_uncollected_winner_reminder_pm_data
      when :merch_packet_ready
        build_merch_packet_ready_pm_data
      when :lottery_ended
        build_lottery_ended_pm_data
      when :lottery_auto_drawn
        build_lottery_auto_drawn_pm_data
      when :onsite_lottery_reminder
        build_onsite_lottery_reminder_pm_data
      end
    end

    # In-app notification data builders

    # The packet title as stored on the packet record, kept in sync with the post
    # by the post_edited hook.
    #
    # @param post [Post] the post backing a lottery packet
    # @returns [String]
    def packet_title_for(post)
      post.lottery_packet&.title.presence ||
        I18n.t("vzekc_verlosung.packet_fallback_title", number: post.post_number)
    end

    def build_ticket_bought_data
      topic = @context[:topic]
      post = @context[:post]
      buyer = @context[:buyer]

      return nil unless topic && post && buyer

      packet_title = packet_title_for(post)

      {
        topic_id: topic.id,
        post_number: post.post_number,
        data: {
          display_username: buyer.username,
          packet_title: packet_title,
        },
      }
    end

    def build_ticket_returned_data
      topic = @context[:topic]
      post = @context[:post]
      returner = @context[:returner]

      return nil unless topic && post && returner

      packet_title = packet_title_for(post)

      {
        topic_id: topic.id,
        post_number: post.post_number,
        data: {
          display_username: returner.username,
          packet_title: packet_title,
        },
      }
    end

    def build_lottery_drawn_data
      topic = @context[:topic]

      return nil unless topic

      {
        topic_id: topic.id,
        post_number: 1,
        data: {
          topic_title: topic.title,
          message: "vzekc_verlosung.notifications.lottery_drawn",
        },
      }
    end

    def build_lottery_won_data
      topic = @context[:topic]
      packet = @context[:packet]
      instance_number = @context[:instance_number] || 1
      total_instances = @context[:total_instances] || 1

      return nil unless topic && packet

      notification_data = {
        packet_title: packet.title,
        instance_number: instance_number,
        total_instances: total_instances,
        message: "vzekc_verlosung.notifications.lottery_won",
      }

      lost_packet_titles = @context[:lost_packet_titles]
      notification_data[:lost_packet_titles] = lost_packet_titles if lost_packet_titles.present?

      { topic_id: topic.id, post_number: packet.post&.post_number || 1, data: notification_data }
    end

    def build_did_not_win_data
      topic = @context[:topic]

      return nil unless topic

      notification_data = {
        topic_title: topic.title,
        message: "vzekc_verlosung.notifications.did_not_win",
      }

      packet_titles = @context[:packet_titles]
      notification_data[:packet_titles] = packet_titles if packet_titles.present?

      { topic_id: topic.id, post_number: 1, data: notification_data }
    end

    def build_new_pickup_offer_data
      donation = @context[:donation]
      offerer = @context[:offerer]

      return nil unless donation&.topic && offerer

      {
        topic_id: donation.topic_id,
        post_number: 1,
        data: {
          display_username: offerer.username,
          topic_title: donation.topic.title,
        },
      }
    end

    def build_new_lottery_interest_data
      donation = @context[:donation]
      interested_user = @context[:interested_user]

      return nil unless donation&.topic && interested_user

      {
        topic_id: donation.topic_id,
        post_number: 1,
        data: {
          display_username: interested_user.username,
          topic_title: donation.topic.title,
        },
      }
    end

    # PM data builders

    def build_winner_pm_data
      topic = @context[:topic]
      packets = @context[:packets]

      return nil unless topic && packets&.any?

      sender = topic.user

      packet_list = packets.map { |packet| "- #{packet[:title]}" }.join("\n")

      packet_titles = packets.map { |p| p[:title] }.join(", ")

      {
        sender: sender,
        title:
          I18n.t(
            "vzekc_verlosung.winner_message.title",
            locale: @recipient.effective_locale,
            packet_titles: packet_titles,
          ),
        body:
          I18n.t(
            "vzekc_verlosung.winner_message.body",
            locale: @recipient.effective_locale,
            username: @recipient.username,
            topic_title: topic.title,
            topic_url: "#{Discourse.base_url}#{topic.relative_url}",
            packet_list: packet_list,
          ),
        subtype: nil, # Not a system message, from lottery owner
      }
    end

    def build_packet_shipped_pm_data
      packet = @context[:packet]
      lottery_topic = @context[:lottery_topic]
      sender = @context[:sender]
      tracking_info = @context[:tracking_info]

      return nil unless packet && lottery_topic && sender

      packet_title = packet.title || "Paket ##{packet.ordinal}"

      body_key =
        (
          if tracking_info.present?
            "notifications.packet_shipped.body_with_tracking"
          else
            "notifications.packet_shipped.body"
          end
        )

      body_params = {
        locale: @recipient.effective_locale,
        username: @recipient.username,
        sender_username: sender.username,
        packet_title: packet_title,
        lottery_title: lottery_topic.title,
        lottery_url: "#{Discourse.base_url}#{lottery_topic.relative_url}",
      }
      body_params[:tracking_info] = tracking_info if tracking_info.present?

      {
        sender: sender,
        title:
          I18n.t(
            "vzekc_verlosung.notifications.packet_shipped.title",
            locale: @recipient.effective_locale,
            packet_title: packet_title,
          ),
        body: I18n.t("vzekc_verlosung.#{body_key}", **body_params),
        subtype: nil, # Not a system message, from lottery owner
      }
    end

    def build_packet_transfer_pm_data
      packet = @context[:packet]
      lottery_topic = @context[:lottery_topic]
      key = "vzekc_verlosung.notifications.#{@type}"
      report =
        if @type == :packet_transfer_received && packet.erhaltungsbericht_required
          I18n.t("#{key}.report_required", locale: @recipient.effective_locale)
        end

      {
        sender: @context[:sender],
        title:
          I18n.t("#{key}.title", locale: @recipient.effective_locale, packet_title: packet.title),
        body: [
          I18n.t(
            "#{key}.body",
            locale: @recipient.effective_locale,
            username: @recipient.username,
            previous_winner: @context[:previous_winner].username,
            new_winner: @context[:new_winner].username,
            packet_title: packet.title,
            lottery_title: lottery_topic.title,
            lottery_url: "#{Discourse.base_url}#{lottery_topic.relative_url}",
            reason: @context[:reason].gsub(/^/, "> "),
          ),
          report,
        ].compact.join("\n"),
        subtype: nil, # Not a system message, from lottery owner
      }
    end

    def build_donation_assigned_pm_data
      donation = @context[:donation]
      contact_info = @context[:contact_info]

      return nil unless donation&.topic && contact_info

      {
        sender: donation.facilitator,
        title:
          I18n.t(
            "vzekc_verlosung.notifications.donation_assigned.title",
            locale: @recipient.effective_locale,
            topic_title: donation.topic.title,
          ),
        body:
          I18n.t(
            "vzekc_verlosung.notifications.donation_assigned.body",
            locale: @recipient.effective_locale,
            username: @recipient.username,
            topic_title: donation.topic.title,
            topic_url: "#{Discourse.base_url}#{donation.topic.relative_url}",
            contact_info: contact_info,
          ),
        subtype: nil, # Not a system message, from facilitator
      }
    end

    def build_draft_reminder_pm_data
      lottery = @context[:lottery]
      topic = lottery&.topic

      return nil unless topic

      {
        sender: Discourse.system_user,
        title: I18n.t("vzekc_verlosung.reminders.draft.title", locale: @recipient.effective_locale),
        body:
          I18n.t(
            "vzekc_verlosung.reminders.draft.body",
            locale: @recipient.effective_locale,
            username: @recipient.username,
            topic_title: topic.title,
            created_at: topic.created_at.strftime("%d.%m.%Y"),
            topic_url: "#{Discourse.base_url}#{topic.relative_url}",
          ),
        subtype: TopicSubtype.system_message,
      }
    end

    def build_donation_select_picker_pm_data
      donation = @context[:donation]
      topic = donation&.topic
      offerers = donation&.pickup_offers&.pending&.includes(:user)&.filter_map(&:user)

      return nil unless topic && offerers.present?

      {
        sender: Discourse.system_user,
        title:
          I18n.t(
            "vzekc_verlosung.reminders.donation_select_picker.title",
            locale: @recipient.effective_locale,
            topic_title: topic.title,
          ),
        body:
          I18n.t(
            "vzekc_verlosung.reminders.donation_select_picker.body",
            locale: @recipient.effective_locale,
            count: offerers.size,
            username: @recipient.username,
            topic_title: topic.title,
            topic_url: "#{Discourse.base_url}#{topic.relative_url}",
            offerers:
              offerers
                .map { "- [#{_1.username}](#{Discourse.base_url}/u/#{_1.encoded_username})" }
                .join("\n"),
          ),
        subtype: TopicSubtype.system_message,
      }
    end

    def build_donation_reminder_pm_data
      donation = @context[:donation]
      topic = donation&.topic

      return nil unless topic

      {
        sender: Discourse.system_user,
        title:
          I18n.t(
            "vzekc_verlosung.reminders.donation.title",
            locale: @recipient.effective_locale,
            topic_title: topic.title,
          ),
        body:
          I18n.t(
            "vzekc_verlosung.reminders.donation.body",
            locale: @recipient.effective_locale,
            username: @recipient.username,
            topic_title: topic.title,
            topic_url: "#{Discourse.base_url}#{topic.relative_url}",
            donor_text: donor_text_without_picker(donation),
          ),
        subtype: TopicSubtype.system_message,
      }
    end

    # The suggested German message to the donor as a Markdown quote
    def donor_text_without_picker(donation)
      I18n
        .t(
          "vzekc_verlosung.reminders.donation.donor_text",
          locale: :de,
          salutation: ["Hallo", donation.donor_name.presence].compact.join(" "),
          sender: @recipient.name.presence || @recipient.username,
        )
        .strip
        .gsub(/^/, "> ")
    end

    def build_ending_tomorrow_reminder_pm_data
      lottery = @context[:lottery]
      topic = lottery&.topic

      return nil unless topic && lottery&.ends_at

      {
        sender: Discourse.system_user,
        title:
          I18n.t(
            "vzekc_verlosung.reminders.ending_tomorrow.title",
            locale: @recipient.effective_locale,
          ),
        body:
          I18n.t(
            "vzekc_verlosung.reminders.ending_tomorrow.body",
            locale: @recipient.effective_locale,
            username: @recipient.username,
            topic_title: topic.title,
            ending_at: lottery.ends_at.strftime("%d.%m.%Y"),
            topic_url: "#{Discourse.base_url}#{topic.relative_url}",
          ),
        subtype: TopicSubtype.system_message,
      }
    end

    def build_ended_reminder_pm_data
      lottery = @context[:lottery]
      topic = lottery&.topic

      return nil unless topic && lottery&.ends_at

      {
        sender: Discourse.system_user,
        title: I18n.t("vzekc_verlosung.reminders.ended.title", locale: @recipient.effective_locale),
        body:
          I18n.t(
            "vzekc_verlosung.reminders.ended.body",
            locale: @recipient.effective_locale,
            username: @recipient.username,
            topic_title: topic.title,
            ended_at: lottery.ends_at.strftime("%d.%m.%Y"),
            topic_url: "#{Discourse.base_url}#{topic.relative_url}",
          ),
        subtype: TopicSubtype.system_message,
      }
    end

    def build_no_participants_reminder_pm_data
      lottery = @context[:lottery]
      topic = lottery&.topic

      return nil unless topic && lottery&.ends_at

      {
        sender: Discourse.system_user,
        title:
          I18n.t(
            "vzekc_verlosung.reminders.no_participants.title",
            locale: @recipient.effective_locale,
          ),
        body:
          I18n.t(
            "vzekc_verlosung.reminders.no_participants.body",
            locale: @recipient.effective_locale,
            username: @recipient.username,
            topic_title: topic.title,
            ended_at: lottery.ends_at.strftime("%d.%m.%Y"),
            topic_url: "#{Discourse.base_url}#{topic.relative_url}",
          ),
        subtype: TopicSubtype.system_message,
      }
    end

    def build_donation_picked_up_reminder_pm_data
      donation = @context[:donation]
      topic = donation&.topic

      return nil unless topic

      {
        sender: Discourse.system_user,
        title:
          I18n.t(
            "vzekc_verlosung.reminders.donation_picked_up.title",
            locale: @recipient.effective_locale,
            topic_title: topic.title,
          ),
        body:
          I18n.t(
            "vzekc_verlosung.reminders.donation_picked_up.body",
            locale: @recipient.effective_locale,
            username: @recipient.username,
            topic_title: topic.title,
            topic_url: "#{Discourse.base_url}#{topic.relative_url}",
          ),
        subtype: TopicSubtype.system_message,
      }
    end

    def build_erhaltungsbericht_reminder_pm_data
      lottery_topic = @context[:lottery_topic]
      packet_post = @context[:packet_post]
      packet_title = @context[:packet_title]
      days_since_collected = @context[:days_since_collected]

      return nil unless lottery_topic && packet_post && packet_title

      packet_url =
        "#{Discourse.base_url}/t/#{lottery_topic.slug}/#{lottery_topic.id}/#{packet_post.post_number}"
      write_report_url = "#{Discourse.base_url}/erhaltungsbericht-schreiben/#{packet_post.id}"
      locale = @recipient.effective_locale
      winner_entry = @context[:winner_entry]

      silence_hint =
        if winner_entry&.can_silence_report_reminders?
          I18n.t(
            "vzekc_verlosung.reminders.erhaltungsbericht.silence_hint",
            locale: locale,
            deadline:
              winner_entry
                .report_reminder_silence_deadline
                .in_time_zone(@recipient.user_option&.timezone.presence || Time.zone)
                .strftime("%d.%m.%Y"),
            silence_url: "#{Discourse.base_url}/erhaltungsbericht-pausieren/#{packet_post.id}",
          )
        else
          I18n.t("vzekc_verlosung.reminders.erhaltungsbericht.overdue_hint", locale: locale)
        end

      {
        sender: Discourse.system_user,
        title:
          I18n.t(
            "vzekc_verlosung.reminders.erhaltungsbericht.title",
            locale: @recipient.effective_locale,
            packet_title: packet_title,
          ),
        body:
          I18n.t(
            "vzekc_verlosung.reminders.erhaltungsbericht.body",
            locale: @recipient.effective_locale,
            username: @recipient.username,
            lottery_title: lottery_topic.title,
            packet_title: packet_title,
            days_since_collected: days_since_collected,
            packet_url: packet_url,
            write_report_url: write_report_url,
            silence_hint: silence_hint,
          ),
        subtype: TopicSubtype.system_message,
      }
    end

    def build_uncollected_owner_reminder_pm_data
      lottery_topic = @context[:lottery_topic]
      uncollected_packets = @context[:uncollected_packets]
      days_since_drawn = @context[:days_since_drawn]

      return nil unless lottery_topic && uncollected_packets&.any?

      locale = @recipient.effective_locale

      packet_list =
        uncollected_packets
          .map do |p|
            state_key =
              if p[:fulfillment_state] == "shipped"
                "vzekc_verlosung.reminders.uncollected_owner.state_shipped"
              else
                "vzekc_verlosung.reminders.uncollected_owner.state_won"
              end
            state_label = I18n.t(state_key, locale: locale)
            line = "- #{p[:title]} — #{p[:winner]} [#{state_label}]"
            if p[:winner_pm_topic_id]
              pm_url = "#{Discourse.base_url}/t/#{p[:winner_pm_topic_id]}"
              line += " — [PM](#{pm_url})"
            end
            line
          end
          .join("\n")

      {
        sender: Discourse.system_user,
        title:
          I18n.t(
            "vzekc_verlosung.reminders.uncollected_owner.title",
            locale: locale,
            uncollected_count: uncollected_packets.count,
          ),
        body:
          I18n.t(
            "vzekc_verlosung.reminders.uncollected_owner.body",
            locale: locale,
            username: @recipient.username,
            topic_title: lottery_topic.title,
            days_since_drawn: days_since_drawn,
            packet_list: packet_list,
            topic_url: "#{Discourse.base_url}/my-lotteries",
            silence_reminders_url: "#{Discourse.base_url}/silence-reminders/#{lottery_topic.id}",
          ),
        subtype: TopicSubtype.system_message,
      }
    end

    def build_uncollected_winner_reminder_pm_data
      lottery_topic = @context[:lottery_topic]
      uncollected_packets = @context[:uncollected_packets]
      days_since_drawn = @context[:days_since_drawn]

      return nil unless lottery_topic && uncollected_packets&.any?

      locale = @recipient.effective_locale

      packet_list =
        uncollected_packets
          .map do |p|
            packet_url = "#{Discourse.base_url}#{lottery_topic.relative_url}/#{p[:post_number]}"
            "- [#{p[:title]}](#{packet_url})"
          end
          .join("\n")

      {
        sender: Discourse.system_user,
        title:
          I18n.t(
            "vzekc_verlosung.reminders.uncollected_winner.title",
            locale: locale,
            uncollected_count: uncollected_packets.count,
          ),
        body:
          I18n.t(
            "vzekc_verlosung.reminders.uncollected_winner.body",
            locale: locale,
            username: @recipient.username,
            topic_title: lottery_topic.title,
            days_since_drawn: days_since_drawn,
            packet_list: packet_list,
            topic_url: "#{Discourse.base_url}/u/#{@recipient.username}/verlosungen?tab=won",
          ),
        subtype: TopicSubtype.system_message,
      }
    end

    def build_merch_packet_ready_pm_data
      donation = @context[:donation]
      topic = donation&.topic
      merch_packet = donation&.merch_packet

      return nil unless topic && merch_packet

      {
        sender: Discourse.system_user,
        title:
          I18n.t(
            "vzekc_verlosung.notifications.merch_packet_ready.title",
            locale: @recipient.effective_locale,
            topic_title: topic.title,
          ),
        body:
          I18n.t(
            "vzekc_verlosung.notifications.merch_packet_ready.body",
            locale: @recipient.effective_locale,
            username: @recipient.username,
            topic_title: topic.title,
            topic_url: "#{Discourse.base_url}#{topic.relative_url}",
            merch_packets_url: "#{Discourse.base_url}/merch-packets?ship=#{merch_packet.id}",
          ),
        subtype: TopicSubtype.system_message,
      }
    end

    def build_lottery_ended_pm_data
      lottery = @context[:lottery]
      topic = lottery&.topic

      return nil unless topic && lottery&.ends_at

      {
        sender: Discourse.system_user,
        title:
          I18n.t(
            "vzekc_verlosung.notifications.lottery_ended.title",
            locale: @recipient.effective_locale,
          ),
        body:
          I18n.t(
            "vzekc_verlosung.notifications.lottery_ended.body",
            locale: @recipient.effective_locale,
            username: @recipient.username,
            topic_title: topic.title,
            ended_at: lottery.ends_at.strftime("%d.%m.%Y"),
            topic_url: "#{Discourse.base_url}#{topic.relative_url}",
          ),
        subtype: TopicSubtype.system_message,
      }
    end

    def build_lottery_auto_drawn_pm_data
      lottery = @context[:lottery]
      topic = lottery&.topic

      return nil unless topic && lottery&.ends_at

      {
        sender: Discourse.system_user,
        title:
          I18n.t(
            "vzekc_verlosung.notifications.lottery_auto_drawn.title",
            locale: @recipient.effective_locale,
          ),
        body:
          I18n.t(
            "vzekc_verlosung.notifications.lottery_auto_drawn.body",
            locale: @recipient.effective_locale,
            username: @recipient.username,
            topic_title: topic.title,
            ended_at: lottery.ends_at.strftime("%d.%m.%Y"),
            topic_url: "#{Discourse.base_url}#{topic.relative_url}",
          ),
        subtype: TopicSubtype.system_message,
      }
    end

    def build_onsite_lottery_reminder_pm_data
      event = @context[:event]
      donation_list = @context[:donation_list]
      days_until = @context[:days_until]

      return nil unless event && donation_list

      {
        sender: Discourse.system_user,
        title:
          I18n.t(
            "vzekc_verlosung.reminders.onsite_lottery.title",
            locale: @recipient.effective_locale,
            event_name: event.name,
            days_until: days_until,
          ),
        body:
          I18n.t(
            "vzekc_verlosung.reminders.onsite_lottery.body",
            locale: @recipient.effective_locale,
            username: @recipient.username,
            event_name: event.name,
            event_date: event.event_date.strftime("%d.%m.%Y"),
            donation_list: donation_list,
            days_until: days_until,
          ),
        subtype: TopicSubtype.system_message,
      }
    end

    def log_notification(success:, error_message: nil)
      NotificationLog.create!(
        recipient_user_id: @recipient.id,
        notification_type: @type.to_s,
        delivery_method: @config[:delivery].to_s,
        lottery_id: extract_lottery_id,
        donation_id: extract_donation_id,
        lottery_packet_id: extract_packet_id,
        topic_id: extract_topic_id,
        post_id: extract_post_id,
        actor_user_id: extract_actor_id,
        payload: @context.transform_values { |v| serialize_for_payload(v) },
        success: success,
        error_message: error_message,
      )
    end

    def extract_lottery_id
      return @context[:lottery]&.id if @context[:lottery]
      return @context[:packet]&.lottery_id if @context[:packet]

      # For notifications with lottery_topic context, look up the lottery
      Lottery.find_by(topic_id: @context[:lottery_topic].id)&.id if @context[:lottery_topic]
    end

    def extract_donation_id
      @context[:donation]&.id
    end

    def extract_packet_id
      @context[:packet]&.id
    end

    def extract_topic_id
      @context[:topic]&.id || @context[:lottery_topic]&.id || @context[:lottery]&.topic_id ||
        @context[:donation]&.topic_id
    end

    def extract_post_id
      @context[:post]&.id || @context[:packet_post]&.id || @context[:packet]&.post_id
    end

    def extract_actor_id
      @context[:buyer]&.id || @context[:returner]&.id || @context[:sender]&.id ||
        @context[:offerer]&.id || @context[:interested_user]&.id
    end

    def serialize_for_payload(value)
      case value
      when ActiveRecord::Base
        { class: value.class.name, id: value.id }
      when Array
        value.map { |v| serialize_for_payload(v) }
      when Hash
        value.transform_values { |v| serialize_for_payload(v) }
      else
        value
      end
    end

    def strip_images_from_markdown(content)
      # Remove markdown images: ![alt](url)
      content = content.gsub(/!\[.*?\]\(.*?\)/, "")

      # Remove HTML img tags
      content = content.gsub(/<img[^>]*>/, "")

      # Remove standalone image URLs that might be on their own line
      content = content.gsub(%r{^\s*https?://\S+\.(jpg|jpeg|png|gif|webp)\s*$}i, "")

      content.strip
    end
  end
end
