# frozen_string_literal: true

# name: vzekc-verlosung
# about: Discourse-Plugin zur Organisation von Hardwareverlosungen
# meta_topic_id: TODO
# version: 0.0.1
# authors: Hans Hübner
# url: https://github.com/vzekc/vzekc-verlosung
# required_version: 2.7.0

# The Anthropic SDK with the dependencies Discourse does not bundle. Loaded on
# first use by VzekcVerlosung::DonationReplyDraft.
gem "opentelemetry-api", "1.12.0", require: false
gem "standardwebhooks", "1.4.2", require: false
gem "anthropic", "2.20.0", require: false

enabled_site_setting :vzekc_verlosung_enabled

register_asset "stylesheets/vzekc-verlosung.scss"
register_asset "stylesheets/lottery-history.scss"
register_asset "stylesheets/donation-widget.scss"
register_asset "stylesheets/my-lotteries.scss"

register_svg_icon "trophy"
register_svg_icon "right-left"
register_svg_icon "dice"
register_svg_icon "wand-magic-sparkles"
register_svg_icon "clock"
register_svg_icon "pen"
register_svg_icon "file"
# file-lines is available in Discourse core by default (no registration needed)
register_svg_icon "gift"
register_svg_icon "box-open"
register_svg_icon "hand-holding-heart"
register_svg_icon "hand-point-up"
register_svg_icon "hand-pointer"
register_svg_icon "user-plus"
register_svg_icon "ticket"
register_svg_icon "calendar-check"
register_svg_icon "calendar-plus"
register_svg_icon "clover"
register_svg_icon "cloud-rain"
register_svg_icon "truck"
register_svg_icon "box"
register_svg_icon "hand-paper"
register_svg_icon "map"

module ::VzekcVerlosung
  PLUGIN_NAME = "vzekc-verlosung"

  # Broadcast new content notification via MessageBus
  #
  # @param section [String] one of: "donations", "lotteries", "merch_packets"
  # @param user_ids [Array<Integer>] optional: restrict notification to specific users
  # @param has_new [Boolean] true when new content exists, false when section is clear
  def self.notify_new_content(section, user_ids: nil, has_new: true)
    message = { type: section, has_new: has_new }
    if user_ids.present?
      MessageBus.publish("/vzekc-verlosung/new-content", message, user_ids: user_ids)
    else
      MessageBus.publish("/vzekc-verlosung/new-content", message)
    end
  end

  # Get user IDs for the merch handlers group
  #
  # @return [Array<Integer>]
  def self.merch_handler_user_ids
    group_name = SiteSetting.vzekc_verlosung_merch_handlers_group_name
    return [] if group_name.blank?
    Group.find_by(name: group_name)&.users&.pluck(:id) || []
  end

  # Check if user has open donation offers they have not opened yet
  #
  # @param user_id [Integer]
  # @return [Boolean]
  def self.has_unread_donations?(user_id)
    Donation
      .where(state: "open")
      .joins(:topic)
      .joins(left_join_topic_users_sql(user_id))
      .where("topic_users.first_visited_at IS NULL")
      .exists?
  end

  # Check if user has unread active lottery topics
  #
  # @param user_id [Integer]
  # @return [Boolean]
  def self.has_unread_lotteries?(user_id)
    Lottery
      .where(state: "active")
      .joins(:topic)
      .joins(left_join_topic_users_sql(user_id))
      .where("topic_users.first_visited_at IS NULL")
      .exists?
  end

  # @param category_id [Integer, nil]
  # @return [Boolean] whether the category is the Erhaltungsberichte category
  def self.erhaltungsbericht_category?(category_id)
    report_category_id = SiteSetting.vzekc_verlosung_erhaltungsberichte_category_id.to_i
    report_category_id.positive? && category_id == report_category_id
  end

  # Check if pending merch packets exist for picked-up/closed donations
  #
  # @return [Boolean]
  def self.has_pending_merch_packets?
    MerchPacket
      .pending
      .joins(:donation)
      .where(vzekc_verlosung_donations: { state: %w[picked_up closed] })
      .exists?
  end

  # Called after a user first visits a topic to check if a new-content
  # indicator should be cleared for that user
  #
  # @param topic_id [Integer]
  # @param user_id [Integer]
  def self.check_new_content_after_visit(topic_id, user_id)
    if Donation.exists?(topic_id: topic_id) && !has_unread_donations?(user_id)
      notify_new_content("donations", user_ids: [user_id], has_new: false)
    end

    if Lottery.exists?(topic_id: topic_id) && !has_unread_lotteries?(user_id)
      notify_new_content("lotteries", user_ids: [user_id], has_new: false)
    end
  end

  # Build LEFT JOIN SQL for topic_users filtered by user_id
  #
  # @param user_id [Integer]
  # @return [String] SQL LEFT JOIN clause
  def self.left_join_topic_users_sql(user_id)
    sanitized = ActiveRecord::Base.sanitize_sql_array(["?", user_id])
    "LEFT JOIN topic_users ON topic_users.topic_id = topics.id AND topic_users.user_id = #{sanitized}"
  end
end

add_admin_route "vzekc_verlosung.admin.notification_logs.nav_title",
                "vzekc-verlosung",
                use_new_show_route: true

require_relative "lib/vzekc_verlosung/donation_email_import"
require_relative "lib/vzekc_verlosung/donation_reply_draft"
require_relative "lib/vzekc_verlosung/engine"
require_relative "lib/vzekc_verlosung/geo"
require_relative "lib/vzekc_verlosung/guardian_extensions"
require_relative "lib/vzekc_verlosung/member_checker"
require_relative "lib/vzekc_verlosung/orphan_cleanup"
require_relative "lib/vzekc_verlosung/requires_lottery_participant"

after_initialize do
  # Detect first topic visits to clear new-content sidebar indicators
  module ::VzekcVerlosung
    module TopicUserTrackVisitExtension
      def track_visit!(topic_id, user_id)
        first_visit = !TopicUser.exists?(topic_id: topic_id, user_id: user_id)
        super
        VzekcVerlosung.check_new_content_after_visit(topic_id, user_id) if first_visit
      end
    end
  end
  TopicUser.singleton_class.prepend(VzekcVerlosung::TopicUserTrackVisitExtension)

  # Clean up orphaned lottery data (lotteries without topics, packets without posts, etc.)
  VzekcVerlosung::OrphanCleanup.run
  # Register custom routes
  Discourse::Application.routes.append do
    get "/lottery-history" => "users#index", :constraints => { format: /(json|html)/ }
    get "/lotteries" => "users#index", :constraints => { format: /(json|html)/ }
    get "/active-donations" => "users#index", :constraints => { format: /(json|html)/ }
    get "/new-lottery" => "list#latest", :constraints => { format: /(json|html)/ }
    get "/merch-packets" => "users#index", :constraints => { format: /(json|html)/ }
    get "u/:username/verlosungen" => "users#show",
        :constraints => {
          username: USERNAME_ROUTE_FORMAT,
        }
  end

  # Add custom notification types to the Notification.types enum
  # Using reloadable_patch ensures types are re-registered after code reloads in development
  reloadable_patch do
    Notification.types[:vzekc_verlosung_published] = 810
    Notification.types[:vzekc_verlosung_drawn] = 811
    Notification.types[:vzekc_verlosung_won] = 812
    Notification.types[:vzekc_verlosung_ticket_bought] = 813
    Notification.types[:vzekc_verlosung_ticket_returned] = 814
    Notification.types[:vzekc_verlosung_did_not_win] = 815
    Notification.types[:vzekc_verlosung_ending_tomorrow] = 816
    Notification.types[:vzekc_verlosung_uncollected_owner_reminder] = 817
    Notification.types[:vzekc_verlosung_uncollected_winner_reminder] = 825
    Notification.types[:vzekc_verlosung_erhaltungsbericht_reminder] = 818
    Notification.types[:vzekc_verlosung_new_pickup_offer] = 819
    Notification.types[:vzekc_verlosung_new_lottery_interest] = 820
    Notification.types[:vzekc_verlosung_ended] = 821
  end

  # Extend Guardian with custom permissions and override can_create_post
  Guardian.prepend VzekcVerlosung::GuardianExtensions

  # Services and controllers are auto-loaded from app/ directories
  # No manual requires needed

  # Add associations to core Discourse models
  add_to_class(:topic, :lottery) { @lottery ||= VzekcVerlosung::Lottery.find_by(topic_id: id) }

  add_to_class(:post, :lottery_packet) do
    @lottery_packet ||= VzekcVerlosung::LotteryPacket.find_by(post_id: id)
  end

  # Add hybrid cleanup with DiscourseEvent hooks + foreign keys
  # Foreign keys handle hard deletes automatically, events allow custom logic
  on(:post_destroyed) do |post, opts, user|
    # Optional: Log or handle packet deletion
    packet = VzekcVerlosung::LotteryPacket.find_by(post_id: post.id)
    Rails.logger.info("Lottery packet deleted with post #{post.id}: #{packet.title}") if packet
  end

  # Add validation to Post model to prevent removing packet titles
  # and prevent deletion of lottery packet posts
  module PostValidationExtensions
    def self.prepended(base)
      base.validate :validate_packet_title_present
      base.before_destroy :prevent_lottery_packet_deletion
    end

    def prevent_lottery_packet_deletion
      # Allow deletion if the topic is being destroyed (cascade delete)
      return if topic&.destroyed? || topic&.marked_for_destruction?

      packet = VzekcVerlosung::LotteryPacket.find_by(post_id: id)
      return unless packet

      # If the packet's lottery no longer exists, the topic was cascade-deleted
      # Allow the post deletion to proceed (cleanup)
      lottery = VzekcVerlosung::Lottery.find_by(id: packet.lottery_id)
      return unless lottery

      errors.add(
        :base,
        I18n.t(
          "vzekc_verlosung.errors.cannot_delete_packet_post",
          ordinal: packet.ordinal,
          title: packet.title,
        ),
      )
      throw :abort
    end

    def validate_packet_title_present
      packet = VzekcVerlosung::LotteryPacket.find_by(post_id: id)
      return unless packet
      return if packet.single_packet_mode?

      # Check if the post still has a valid packet title heading
      unless VzekcVerlosung::TitleExtractor.has_title?(raw)
        errors.add(
          :base,
          I18n.t("vzekc_verlosung.errors.packet_title_required", ordinal: packet.ordinal),
        )
        return
      end

      # Extract ordinal from post content
      post_ordinal = VzekcVerlosung::TitleExtractor.extract_packet_number(raw)
      if post_ordinal != packet.ordinal
        errors.add(
          :base,
          I18n.t(
            "vzekc_verlosung.errors.packet_ordinal_mismatch",
            expected: packet.ordinal,
            actual: post_ordinal,
          ),
        )
      end

      # Extract and validate title length
      title = VzekcVerlosung::TitleExtractor.extract_title(raw)
      if title.present?
        # Count non-whitespace characters
        non_whitespace_count = title.gsub(/\s/, "").length
        if non_whitespace_count < 3
          errors.add(:base, I18n.t("vzekc_verlosung.errors.packet_title_too_short", minimum: 3))
        end
      end
    end
  end

  Post.prepend PostValidationExtensions

  # Add validation to Topic model to prevent category changes for lottery topics
  module TopicValidationExtensions
    def self.prepended(base)
      base.validate :validate_lottery_category_unchanged
    end

    def validate_lottery_category_unchanged
      return unless category_id_changed?

      lottery = VzekcVerlosung::Lottery.find_by(topic_id: id)
      return unless lottery

      errors.add(:category_id, I18n.t("vzekc_verlosung.errors.cannot_change_lottery_category"))
    end
  end

  Topic.prepend TopicValidationExtensions

  # Sync packet title from post content to database when edited
  on(:post_edited) do |post, topic_changed, user|
    packet = VzekcVerlosung::LotteryPacket.find_by(post_id: post.id)
    next unless packet

    # In single packet mode the packet is the opening post, whose heading is the
    # lottery description. The packet title follows the topic title instead.
    if packet.single_packet_mode?
      topic_title = post.topic&.title
      packet.update!(title: topic_title) if topic_title.present? && topic_title != packet.title
      next
    end

    # Extract new title from post markdown
    new_title = VzekcVerlosung::TitleExtractor.extract_title(post.raw)

    if new_title.present? && new_title != packet.title
      Rails.logger.info(
        "Syncing packet #{packet.ordinal} title: '#{packet.title}' → '#{new_title}'",
      )
      packet.update!(title: new_title)
    elsif new_title.blank?
      Rails.logger.warn(
        "Could not extract title from packet post #{post.id}, keeping database title: '#{packet.title}'",
      )
    end
  end

  on(:topic_recovered) do |topic, user|
    lottery = VzekcVerlosung::Lottery.find_by(topic_id: topic.id)
    lottery.source_winner&.mark_complete! if lottery && !lottery.no_participants?
  end

  on(:topic_destroyed) do |topic, user|
    # Log lottery deletion (foreign key cascade will delete the lottery)
    lottery = VzekcVerlosung::Lottery.find_by(topic_id: topic.id)
    Rails.logger.info("Lottery deleted with topic #{topic.id}, state: #{lottery.state}") if lottery
    lottery.source_winner&.reopen_after_relottery! if lottery && !lottery.drawn?

    # Log donation topic deletion (foreign key cascade will delete the donation)
    donation = VzekcVerlosung::Donation.find_by(topic_id: topic.id)
    if donation
      Rails.logger.info(
        "Donation topic #{topic.id} deleted, cascading to donation #{donation.id}, state: #{donation.state}",
      )
    end

    # Log Erhaltungsbericht deletion (foreign key nullify will clear the link)
    # Check if this topic is an Erhaltungsbericht linked to a donation
    donation_with_eb = VzekcVerlosung::Donation.find_by(erhaltungsbericht_topic_id: topic.id)
    if donation_with_eb
      Rails.logger.info(
        "Erhaltungsbericht topic #{topic.id} deleted, unlinking from donation #{donation_with_eb.id}",
      )
    end

    # Check if this topic is an Erhaltungsbericht linked to a lottery packet
    packet_with_eb = VzekcVerlosung::LotteryPacket.find_by(erhaltungsbericht_topic_id: topic.id)
    if packet_with_eb
      Rails.logger.info(
        "Erhaltungsbericht topic #{topic.id} deleted, unlinking from packet #{packet_with_eb.id}",
      )
    end
  end

  # User preferences: Lottery list display settings
  register_user_custom_field_type("vzekc_lottery_list_date_mode", :string, max_length: 10)
  register_editable_user_custom_field("vzekc_lottery_list_date_mode")
  DiscoursePluginRegistry.serialized_current_user_fields << "vzekc_lottery_list_date_mode"

  register_user_custom_field_type("vzekc_lottery_list_sort_mode", :string, max_length: 10)
  register_editable_user_custom_field("vzekc_lottery_list_sort_mode")
  DiscoursePluginRegistry.serialized_current_user_fields << "vzekc_lottery_list_sort_mode"

  add_to_serializer(:current_user, :vzekc_verlosung_can_participate) do
    scope.can_participate_in_lotteries?
  end

  add_to_serializer(:current_user, :vzekc_verlosung_min_duration_days) do
    VzekcVerlosung::Lottery.min_duration_days_for(object)
  end

  # DEPRECATED: Custom fields registrations (replaced by normalized tables)
  # Register custom fields still used for Erhaltungsberichte (cross-plugin references)
  # packet_post_id: Post ID of the packet in the lottery (for Erhaltungsberichte)
  register_topic_custom_field_type("packet_post_id", :integer)
  # packet_topic_id: Topic ID of the lottery (for Erhaltungsberichte)
  register_topic_custom_field_type("packet_topic_id", :integer)
  # donation_id: Donation ID (for Erhaltungsberichte created from donations)
  register_topic_custom_field_type("donation_id", :integer)

  # Add helper methods to Topic class to safely access lottery fields
  add_to_class(:topic, :lottery_state) { lottery&.state }

  add_to_class(:topic, :lottery_ends_at) { lottery&.ends_at }

  add_to_class(:topic, :lottery_draft?) { lottery&.draft? || false }

  add_to_class(:topic, :lottery_active?) { lottery&.active? || false }

  add_to_class(:topic, :lottery_finished?) { lottery&.finished? || false }

  add_to_class(:topic, :lottery_results) { lottery&.results }

  add_to_class(:topic, :lottery_drawn_at) { lottery&.drawn_at }

  add_to_class(:topic, :lottery_drawn?) { lottery&.drawn? || false }

  # Add lottery packet data to post serializer
  add_to_serializer(:post, :is_lottery_packet) do
    VzekcVerlosung::LotteryPacket.exists?(post_id: object.id)
  end

  add_to_serializer(:post, :is_abholerpaket) do
    packet = VzekcVerlosung::LotteryPacket.find_by(post_id: object.id)
    packet&.abholerpaket == true
  end

  add_to_serializer(:post, :is_lottery_intro) do
    # Intro is the first post in a lottery topic
    lottery = VzekcVerlosung::Lottery.find_by(topic_id: object.topic_id)
    lottery.present? && object.post_number == 1
  end

  add_to_serializer(:post, :lottery_winner) do
    packet =
      VzekcVerlosung::LotteryPacket.includes(:lottery_packet_winners).find_by(post_id: object.id)
    packet&.winners&.first&.username
  end

  add_to_serializer(:post, :lottery_packet_ordinal) do
    packet = VzekcVerlosung::LotteryPacket.find_by(post_id: object.id)
    packet&.ordinal
  end

  add_to_serializer(:post, :erhaltungsbericht_required) do
    packet = VzekcVerlosung::LotteryPacket.find_by(post_id: object.id)
    packet&.erhaltungsbericht_required
  end

  add_to_serializer(:post, :packet_price_cents) do
    packet = VzekcVerlosung::LotteryPacket.find_by(post_id: object.id)
    packet&.price_cents
  end

  add_to_serializer(:post, :packet_price_reason) do
    packet = VzekcVerlosung::LotteryPacket.find_by(post_id: object.id)
    packet&.price_reason
  end

  # Include collection timestamp for lottery owner and winner
  add_to_serializer(
    :post,
    :packet_collected_at,
    include_condition: -> { VzekcVerlosung::LotteryPacket.exists?(post_id: object.id) },
  ) do
    packet =
      VzekcVerlosung::LotteryPacket.includes(:lottery_packet_winners).find_by(post_id: object.id)
    return nil unless packet

    # Show to lottery owner or a winner
    topic = object.topic
    return nil unless topic

    # Check if current user is one of the winners
    user_winner_entry =
      scope.user && packet.lottery_packet_winners.find { |w| w.winner_user_id == scope.user.id }
    is_authorized = topic.user_id == scope.user&.id || user_winner_entry.present?
    return nil unless is_authorized

    # Return the user's collected_at if they're a winner, or first winner's for owner
    if user_winner_entry
      user_winner_entry.collected_at
    else
      packet.lottery_packet_winners.ordered.first&.collected_at
    end
  end

  # Include erhaltungsbericht topic ID (only if topic still exists)
  # Returns the current user's erhaltungsbericht if they're a winner, otherwise nil
  add_to_serializer(
    :post,
    :erhaltungsbericht_topic_id,
    include_condition: -> { VzekcVerlosung::LotteryPacket.exists?(post_id: object.id) },
  ) do
    return nil unless scope.user

    packet =
      VzekcVerlosung::LotteryPacket.includes(
        lottery_packet_winners: :erhaltungsbericht_topic,
      ).find_by(post_id: object.id)
    return nil unless packet

    # Find the current user's winner entry
    user_winner_entry = packet.lottery_packet_winners.find { |w| w.winner_user_id == scope.user.id }
    return nil unless user_winner_entry

    topic_id = user_winner_entry.erhaltungsbericht_topic_id
    return nil unless topic_id

    # Check if the topic still exists
    user_winner_entry.erhaltungsbericht_topic.present? ? topic_id : nil
  end

  # Add lottery data to topic serializers
  add_to_serializer(:topic_view, :lottery_state) do
    lottery = VzekcVerlosung::Lottery.find_by(topic_id: object.topic.id)
    lottery&.state
  end

  add_to_serializer(:topic_view, :lottery_ends_at) do
    lottery = VzekcVerlosung::Lottery.find_by(topic_id: object.topic.id)
    lottery&.ends_at
  end

  add_to_serializer(:topic_view, :lottery_results) do
    lottery = VzekcVerlosung::Lottery.find_by(topic_id: object.topic.id)
    lottery&.results
  end

  add_to_serializer(:topic_view, :lottery_drawn_at) do
    lottery = VzekcVerlosung::Lottery.find_by(topic_id: object.topic.id)
    lottery&.drawn_at
  end

  add_to_serializer(:topic_view, :lottery_drawing_mode) do
    lottery = VzekcVerlosung::Lottery.find_by(topic_id: object.topic.id)
    lottery&.drawing_mode
  end

  add_to_serializer(:topic_view, :lottery_auto_draw) do
    lottery = VzekcVerlosung::Lottery.find_by(topic_id: object.topic.id)
    lottery&.auto_draws_on_end? || false
  end

  add_to_serializer(:topic_view, :lottery_packet_mode) do
    lottery = VzekcVerlosung::Lottery.find_by(topic_id: object.topic.id)
    lottery&.packet_mode || "mehrere" # Default to "mehrere" for backward compatibility
  end

  add_to_serializer(:topic_view, :lottery_duration_days) do
    lottery = VzekcVerlosung::Lottery.find_by(topic_id: object.topic.id)
    lottery&.duration_days
  end

  # Add all lottery packets data to topic view to prevent AJAX requests
  # This eliminates the need for lottery-intro-summary to fetch packet data
  add_to_serializer(:topic_view, :lottery_packets) do
    lottery = VzekcVerlosung::Lottery.find_by(topic_id: object.topic.id)
    return [] unless lottery

    # Get lottery packets with eager loading
    lottery_packets =
      lottery
        .lottery_packets
        .includes(
          :post,
          lottery_packet_winners: [
            :winner,
            :erhaltungsbericht_topic,
            :winner_pm_topic,
            { packet_transfers: :from_user, relotteries: :topic },
          ],
          lottery_tickets: :user,
        )
        .order("posts.post_number")

    lottery_packets
      .map do |packet|
        # Skip packets where the post has been deleted
        next if packet.post.nil?

        # Get tickets and users for this packet
        tickets = packet.lottery_tickets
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

        # Get winners from junction table
        winners =
          packet.lottery_packet_winners.ordered.map do |lpw|
            winner_data = {
              instance_number: lpw.instance_number,
              id: lpw.winner.id,
              username: lpw.winner.username,
              name: lpw.winner.name,
              avatar_template: lpw.winner.avatar_template,
              fulfillment_state: lpw.fulfillment_state,
              transferred_from: lpw.transferred_from_username,
              relottery_url: lpw.relottery_url,
              relottery_running: lpw.relottery_running?,
            }

            # Include erhaltungsbericht_topic_id only if topic still exists
            if lpw.erhaltungsbericht_topic_id && lpw.erhaltungsbericht_topic
              winner_data[:erhaltungsbericht_topic_id] = lpw.erhaltungsbericht_topic_id
            end

            # Include winner_pm_topic_id for lottery owner only, if topic still exists
            if scope.user&.id == object.topic.user_id && lpw.winner_pm_topic_id &&
                 lpw.winner_pm_topic
              winner_data[:winner_pm_topic_id] = lpw.winner_pm_topic_id
            end

            # Include shipped_at and collected_at for lottery owner or this winner
            is_this_winner = scope.user&.id == lpw.winner_user_id
            is_authorized = object.topic.user_id == scope.user&.id || is_this_winner
            winner_data[:shipped_at] = lpw.shipped_at if is_authorized && lpw.shipped_at
            winner_data[:collected_at] = lpw.collected_at if is_authorized && lpw.collected_at
            winner_data[:unclaimed_at] = lpw.unclaimed_at if is_authorized && lpw.unclaimed_at

            winner_data
          end

        packet_data = {
          post_id: packet.post_id,
          post_number: packet.post.post_number,
          title: packet.title,
          quantity: packet.quantity,
          ticket_count: ticket_count,
          winners: winners,
          users: users,
          ordinal: packet.ordinal,
          abholerpaket: packet.abholerpaket,
          erhaltungsbericht_required: packet.erhaltungsbericht_required,
          state: packet.state,
        }

        # Include owner-only fields
        if scope.user&.id == object.topic.user_id
          packet_data[:notifications_silenced] = packet.notifications_silenced
        end

        packet_data
      end
      .compact
  end

  # Packet data for winner PM topics
  # Returns all packets linked to this PM via LotteryPacketWinner.winner_pm_topic_id
  add_to_serializer(
    :topic_view,
    :winner_pm_packets,
    include_condition: -> do
      topic = object.topic
      topic.archetype == Archetype.private_message && scope.user&.id == topic.user_id &&
        VzekcVerlosung::LotteryPacketWinner.exists?(winner_pm_topic_id: topic.id)
    end,
  ) do
    topic = object.topic

    winner_entries =
      VzekcVerlosung::LotteryPacketWinner.where(winner_pm_topic_id: topic.id).includes(
        :winner,
        :erhaltungsbericht_topic,
        packet_transfers: :from_user,
        relotteries: :topic,
        lottery_packet: {
          post: :topic,
          lottery: :topic,
        },
      )

    winner_entries
      .map do |lpw|
        packet = lpw.lottery_packet
        next unless packet&.post&.topic && packet.lottery&.topic

        lottery_topic = packet.lottery.topic

        winner_data = {
          instance_number: lpw.instance_number,
          id: lpw.winner.id,
          username: lpw.winner.username,
          name: lpw.winner.name,
          avatar_template: lpw.winner.avatar_template,
          fulfillment_state: lpw.fulfillment_state,
          transferred_from: lpw.transferred_from_username,
          relottery_url: lpw.relottery_url,
          relottery_running: lpw.relottery_running?,
        }
        winner_data[:shipped_at] = lpw.shipped_at if lpw.shipped_at
        winner_data[:collected_at] = lpw.collected_at if lpw.collected_at
        winner_data[:unclaimed_at] = lpw.unclaimed_at if lpw.unclaimed_at
        if lpw.erhaltungsbericht_topic_id && lpw.erhaltungsbericht_topic
          winner_data[:erhaltungsbericht_topic_id] = lpw.erhaltungsbericht_topic_id
        end

        {
          post_id: packet.post_id,
          post_number: packet.post.post_number,
          title: packet.title,
          ordinal: packet.ordinal,
          quantity: packet.quantity,
          note: lpw.note,
          notifications_silenced: packet.notifications_silenced,
          abholerpaket: packet.abholerpaket,
          erhaltungsbericht_required: packet.erhaltungsbericht_required,
          state: packet.state,
          lottery_topic_id: lottery_topic.id,
          lottery_topic_title: lottery_topic.title,
          lottery_topic_slug: lottery_topic.slug,
          winner: winner_data,
        }
      end
      .compact
  end

  # Add ticket status to packet posts to prevent AJAX requests
  # This eliminates the need for lottery-widget to fetch ticket data
  add_to_serializer(
    :post,
    :packet_ticket_status,
    include_condition: -> { VzekcVerlosung::LotteryPacket.exists?(post_id: object.id) },
  ) do
    packet =
      VzekcVerlosung::LotteryPacket.includes(
        lottery_packet_winners: [
          :winner,
          :erhaltungsbericht_topic,
          :winner_pm_topic,
          { packet_transfers: :from_user, relotteries: :topic },
        ],
      ).find_by(post_id: object.id)
    return nil unless packet

    # Get tickets with user data
    tickets = VzekcVerlosung::LotteryTicket.where(post_id: object.id).includes(:user)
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

    topic = object.topic

    # Get winners data from junction table
    winners =
      packet.lottery_packet_winners.ordered.map do |lpw|
        winner_data = {
          instance_number: lpw.instance_number,
          id: lpw.winner.id,
          username: lpw.winner.username,
          name: lpw.winner.name,
          avatar_template: lpw.winner.avatar_template,
          fulfillment_state: lpw.fulfillment_state,
          transferred_from: lpw.transferred_from_username,
          relottery_url: lpw.relottery_url,
          relottery_running: lpw.relottery_running?,
        }

        # Include erhaltungsbericht_topic_id only if topic still exists
        if lpw.erhaltungsbericht_topic_id && lpw.erhaltungsbericht_topic
          winner_data[:erhaltungsbericht_topic_id] = lpw.erhaltungsbericht_topic_id
        end

        # Include winner_pm_topic_id for lottery owner only, if topic still exists
        if scope.user&.id == topic&.user_id && lpw.winner_pm_topic_id && lpw.winner_pm_topic
          winner_data[:winner_pm_topic_id] = lpw.winner_pm_topic_id
        end

        # Include shipped_at and collected_at for lottery owner or this winner
        is_this_winner = scope.user&.id == lpw.winner_user_id
        is_authorized = topic&.user_id == scope.user&.id || is_this_winner
        winner_data[:shipped_at] = lpw.shipped_at if is_authorized && lpw.shipped_at
        winner_data[:collected_at] = lpw.collected_at if is_authorized && lpw.collected_at
        winner_data[:unclaimed_at] = lpw.unclaimed_at if is_authorized && lpw.unclaimed_at

        winner_data
      end

    {
      has_ticket:
        scope.user &&
          VzekcVerlosung::LotteryTicket.exists?(post_id: object.id, user_id: scope.user.id),
      ticket_count: ticket_count,
      quantity: packet.quantity,
      users: users,
      winners: winners,
      notifications_silenced: packet.notifications_silenced,
      state: packet.state,
    }
  end

  # Preload lottery association for topic lists to prevent N+1 queries
  add_class_method(:topic_list, :preloaded_lottery_data) do
    @preloaded_lottery_data ||=
      VzekcVerlosung::Lottery.where(topic_id: topics.map(&:id)).index_by(&:topic_id)
  end

  add_to_serializer(:topic_list_item, :lottery_state) { object.lottery&.state }

  add_to_serializer(:topic_list_item, :lottery_ends_at) { object.lottery&.ends_at }

  add_to_serializer(:topic_list_item, :lottery_results) { object.lottery&.results }

  add_to_serializer(:topic_list_item, :lottery_drawing_mode) { object.lottery&.drawing_mode }

  add_to_serializer(:topic_list_item, :lottery_all_reports_written) do
    object.lottery&.all_required_reports_written?
  end

  add_to_serializer(:topic_list_item, :lottery_completion_status) do
    object.lottery&.completion_status
  end

  # Register custom field for Erhaltungsbericht donation source
  register_topic_custom_field_type("donation_id", :integer)

  # Add helper method to Topic class
  # Directly query the custom field to avoid strict preload enforcement
  add_to_class(:topic, :erhaltungsbericht_donation_id) do
    return @erhaltungsbericht_donation_id if defined?(@erhaltungsbericht_donation_id)
    @erhaltungsbericht_donation_id =
      TopicCustomField.where(topic_id: id, name: "donation_id").pick(:value)&.to_i
  end

  # The lottery win an Erhaltungsbericht topic reports on, with the packet and
  # lottery topic loaded for building the source link. Only topics in the
  # Erhaltungsberichte category can be reports, so other topics cost no query.
  add_to_class(:topic, :erhaltungsbericht_source_winner_entry) do
    if defined?(@erhaltungsbericht_source_winner_entry)
      return @erhaltungsbericht_source_winner_entry
    end
    @erhaltungsbericht_source_winner_entry =
      if VzekcVerlosung.erhaltungsbericht_category?(category_id)
        VzekcVerlosung::LotteryPacketWinner.includes(
          lottery_packet: [:post, { lottery: :topic }],
        ).find_by(erhaltungsbericht_topic_id: id)
      end
  end

  add_to_class(:topic, :erhaltungsbericht_source_winner_entry=) do |winner_entry|
    @erhaltungsbericht_source_winner_entry = winner_entry
  end

  # Link data pointing an Erhaltungsbericht back to the lottery packet it
  # reports on, for viewers who can see the lottery.
  #
  # @param guardian [Guardian]
  add_to_class(:topic, :erhaltungsbericht_source_packet) do |guardian|
    packet = erhaltungsbericht_source_winner_entry&.lottery_packet
    lottery_topic = packet&.lottery&.topic
    return nil unless lottery_topic && packet.post && guardian.can_see?(lottery_topic)

    {
      lottery_title: lottery_topic.title,
      lottery_url: lottery_topic.relative_url,
      packet_title: packet.title,
      packet_url: "#{lottery_topic.relative_url}/#{packet.post.post_number}",
    }
  end

  # Loads the source wins of all Erhaltungsberichte in a topic list in one query.
  TopicList.on_preload do |topics, _topic_list|
    next unless SiteSetting.vzekc_verlosung_enabled

    reports = topics.select { |t| VzekcVerlosung.erhaltungsbericht_category?(t.category_id) }
    next if reports.empty?

    winner_entries =
      VzekcVerlosung::LotteryPacketWinner
        .includes(lottery_packet: [:post, { lottery: :topic }])
        .where(erhaltungsbericht_topic_id: reports.map(&:id))
        .index_by(&:erhaltungsbericht_topic_id)
    reports.each { |t| t.erhaltungsbericht_source_winner_entry = winner_entries[t.id] }
  end

  # Include packet reference fields for Erhaltungsberichte
  add_to_serializer(:topic_view, :packet_post_id) do
    object.topic.erhaltungsbericht_source_winner_entry&.lottery_packet&.post_id
  end

  add_to_serializer(:topic_view, :packet_topic_id) do
    object.topic.erhaltungsbericht_source_winner_entry&.lottery_packet&.lottery&.topic_id
  end

  # Include donation source link for Erhaltungsberichte from donations
  # Returns complete link data to avoid additional HTTP requests in JavaScript
  # Add to both basic_topic (for lists) and topic_view (for full page)
  add_to_serializer(
    :basic_topic,
    :erhaltungsbericht_source_donation,
    include_condition: -> { object.erhaltungsbericht_donation_id.present? },
  ) do
    donation_id = object.erhaltungsbericht_donation_id
    return nil unless donation_id

    donation = VzekcVerlosung::Donation.find_by(id: donation_id)
    return nil unless donation&.topic

    { id: donation.topic.id, title: donation.topic.title, url: donation.topic.url }
  end

  add_to_serializer(
    :topic_view,
    :erhaltungsbericht_source_donation,
    include_condition: -> { object.topic.erhaltungsbericht_donation_id.present? },
  ) do
    donation_id = object.topic.erhaltungsbericht_donation_id
    return nil unless donation_id

    donation = VzekcVerlosung::Donation.find_by(id: donation_id)
    return nil unless donation&.topic

    { id: donation.topic.id, title: donation.topic.title, url: donation.topic.url }
  end

  # Include lottery packet source link for Erhaltungsberichte from lottery packets
  # Add to both basic_topic (for lists) and topic_view (for full page)
  add_to_serializer(
    :basic_topic,
    :erhaltungsbericht_source_packet,
    include_condition: -> { object.erhaltungsbericht_source_packet(scope).present? },
  ) { object.erhaltungsbericht_source_packet(scope) }

  add_to_serializer(
    :topic_view,
    :erhaltungsbericht_source_packet,
    include_condition: -> { object.topic.erhaltungsbericht_source_packet(scope).present? },
  ) { object.topic.erhaltungsbericht_source_packet(scope) }

  # Legacy fields for backward compatibility (kept for existing code)
  add_to_serializer(:basic_topic, :erhaltungsbericht_donation_id) do
    object.erhaltungsbericht_donation_id
  end

  add_to_serializer(:basic_topic, :packet_post_id) do
    object.erhaltungsbericht_source_winner_entry&.lottery_packet&.post_id
  end

  add_to_serializer(:basic_topic, :packet_topic_id) do
    object.erhaltungsbericht_source_winner_entry&.lottery_packet&.lottery&.topic_id
  end

  # Whitelist packet reference parameters for topic creation
  add_permitted_post_create_param(:packet_post_id)
  add_permitted_post_create_param(:packet_topic_id)
  # Whitelist erhaltungsbericht_donation_id for Erhaltungsberichte from donations
  add_permitted_post_create_param(:erhaltungsbericht_donation_id)

  # Register callback to establish bidirectional link when Erhaltungsbericht is created
  on(:topic_created) do |topic, opts, user|
    # Handle Erhaltungsbericht from lottery packet (all packets including Abholerpaket)
    packet_post_id = opts[:packet_post_id]&.to_i
    packet_topic_id = opts[:packet_topic_id]&.to_i

    if packet_post_id.present? && packet_topic_id.present?
      # CRITICAL: Only treat this as an Erhaltungsbericht if the topic was
      # actually created in the Erhaltungsberichte category. The composer's
      # category chooser is editable, so a user can submit the report under a
      # different category (e.g. the parent Vereinsspenden). Linking such a
      # topic produces a report that is correctly linked but filed in the wrong
      # category and cannot be moved later (duplicate-title guard). Mirror the
      # donation branch below, which already guards on category.
      erhaltungsberichte_category_id =
        SiteSetting.vzekc_verlosung_erhaltungsberichte_category_id.to_i

      if erhaltungsberichte_category_id <= 0 || topic.category_id != erhaltungsberichte_category_id
        Rails.logger.warn(
          "Topic #{topic.id} has packet_post_id #{packet_post_id} but is in category " \
            "#{topic.category_id.inspect}, not the Erhaltungsberichte category " \
            "#{erhaltungsberichte_category_id.inspect} - skipping erhaltungsbericht link",
        )
      else
        # Save packet reference to topic custom fields (for backward compatibility)
        topic.custom_fields["packet_post_id"] = packet_post_id
        topic.custom_fields["packet_topic_id"] = packet_topic_id
        topic.save_custom_fields

        # Find the lottery packet
        packet =
          VzekcVerlosung::LotteryPacket.includes(:lottery_packet_winners).find_by(
            post_id: packet_post_id,
          )
        if packet
          # Verify the post belongs to the correct topic
          if packet.post.topic_id == packet_topic_id
            # Verify the user is one of the winners and link to their winner entry
            winner_entry = packet.lottery_packet_winners.find { |w| w.winner_user_id == user.id }
            if winner_entry
              # Establish reverse link from winner entry to Erhaltungsbericht
              winner_entry.link_report!(topic)
            end
          end
        end
      end
    end

    # Handle Erhaltungsbericht from donation
    # Read from erhaltungsbericht_donation_id parameter (sent by erhaltungsbericht-composer.js)
    erhaltungsbericht_donation_id = opts[:erhaltungsbericht_donation_id]&.to_i

    if erhaltungsbericht_donation_id.present?
      # CRITICAL: Check if this is actually an Erhaltungsbericht topic,
      # not a donation topic. Both pass donation_id, so we distinguish by category.
      erhaltungsberichte_category_id =
        SiteSetting.vzekc_verlosung_erhaltungsberichte_category_id.to_i

      if erhaltungsberichte_category_id.present? &&
           topic.category_id == erhaltungsberichte_category_id
        # This is an Erhaltungsbericht topic - link it to the donation
        # Save donation_id to topic custom fields for UI lookups
        topic.custom_fields["donation_id"] = erhaltungsbericht_donation_id
        topic.save_custom_fields

        # Set business state: Link Erhaltungsbericht topic to donation
        donation = VzekcVerlosung::Donation.find_by(id: erhaltungsbericht_donation_id)
        if donation
          donation.update!(erhaltungsbericht_topic_id: topic.id)
          Rails.logger.info("Linked Erhaltungsbericht topic #{topic.id} to donation #{donation.id}")
        else
          Rails.logger.warn(
            "Could not find donation #{erhaltungsbericht_donation_id} for Erhaltungsbericht topic #{topic.id}",
          )
        end
      else
        # This is a donation topic - donation_id is just for reference, don't set erhaltungsbericht_topic_id
        Rails.logger.debug(
          "Topic #{topic.id} has donation_id #{erhaltungsbericht_donation_id} but is not in Erhaltungsberichte category - skipping erhaltungsbericht link",
        )
      end
    end
  end

  # Sync erhaltungsbericht template to category whenever it changes
  on(:site_setting_changed) do |name, old_value, new_value|
    sync_template =
      lambda do |template|
        category_id = SiteSetting.vzekc_verlosung_erhaltungsberichte_category_id
        next if category_id.blank?

        category = Category.find_by(id: category_id)
        next unless category

        Category.where(id: category.id).update_all(topic_template: template)
        Rails.logger.info("Synced erhaltungsbericht template to category #{category_id}")
      end

    if name == :vzekc_verlosung_erhaltungsbericht_template
      sync_template.call(new_value)
    elsif name == :vzekc_verlosung_erhaltungsberichte_category_id
      # When category changes, sync current template to new category
      sync_template.call(SiteSetting.vzekc_verlosung_erhaltungsbericht_template)
    end
  end

  # Perform initial sync when plugin loads
  if SiteSetting.vzekc_verlosung_enabled
    category_id = SiteSetting.vzekc_verlosung_erhaltungsberichte_category_id
    template = SiteSetting.vzekc_verlosung_erhaltungsbericht_template

    if category_id.present? && template.present?
      category = Category.find_by(id: category_id)
      if category
        Category.where(id: category.id).update_all(topic_template: template)
        Rails.logger.info(
          "Synced erhaltungsbericht template to category #{category_id} on plugin load",
        )
      end
    end
  end

  # Note: Lottery creation now happens via dedicated endpoint
  # POST /vzekc-verlosung/lotteries (see LotteriesController#create)

  # ========== DONATION SYSTEM ==========

  # Add associations to core Discourse models
  add_to_class(:topic, :donation) { @donation ||= VzekcVerlosung::Donation.find_by(topic_id: id) }

  # Add donation data to post serializer
  add_to_serializer(:post, :is_donation_post) do
    # Donation post is the first post in a donation topic
    return false unless object.post_number == 1
    VzekcVerlosung::Donation.exists?(topic_id: object.topic_id)
  end

  add_to_serializer(:post, :donation_data, include_condition: -> { object.post_number == 1 }) do
    donation = VzekcVerlosung::Donation.find_by(topic_id: object.topic_id)
    next unless donation

    lottery_topic = donation.lottery&.topic
    lottery_data =
      if lottery_topic
        { id: donation.lottery.id, topic_id: lottery_topic.id, url: lottery_topic.url }
      end

    onsite_event = donation.onsite_lottery_event
    onsite_lottery_event_data =
      if onsite_event
        { id: onsite_event.id, name: onsite_event.name, event_date: onsite_event.event_date }
      end

    {
      id: donation.id,
      state: donation.state,
      postcode: donation.postcode,
      creator_user_id: donation.creator_user_id,
      published_at: donation.published_at,
      lottery_id: donation.lottery&.id,
      lottery: lottery_data,
      onsite_lottery_event: onsite_lottery_event_data,
    }
  end

  # Add donation data to topic serializers
  add_to_serializer(:topic_view, :donation_state) do
    donation = VzekcVerlosung::Donation.find_by(topic_id: object.topic.id)
    donation&.state
  end

  add_to_serializer(:topic_view, :donation_data) do
    donation = VzekcVerlosung::Donation.find_by(topic_id: object.topic.id)
    return nil unless donation

    lottery_topic = donation.lottery&.topic
    lottery_data =
      if lottery_topic
        { id: donation.lottery.id, topic_id: lottery_topic.id, url: lottery_topic.url }
      end

    onsite_event = donation.onsite_lottery_event
    onsite_lottery_event_data =
      if onsite_event
        { id: onsite_event.id, name: onsite_event.name, event_date: onsite_event.event_date }
      end

    {
      id: donation.id,
      state: donation.state,
      postcode: donation.postcode,
      creator_user_id: donation.creator_user_id,
      published_at: donation.published_at,
      lottery_id: donation.lottery&.id,
      lottery: lottery_data,
      onsite_lottery_event: onsite_lottery_event_data,
    }
  end

  # Whitelist donation_id parameter for topic creation
  add_permitted_post_create_param(:donation_id)

  # Hook into topic creation to link donation_id from composer
  on(:topic_created) do |topic, opts, user|
    Rails.logger.info(
      "[VzekcVerlosung] topic_created hook fired: topic=#{topic.id}, user=#{user.username}, opts=#{opts.inspect}",
    )

    donation_id = opts[:donation_id]&.to_i
    if donation_id.blank?
      Rails.logger.info("[VzekcVerlosung] No donation_id found in opts")
      next
    end

    # Find the donation
    donation = VzekcVerlosung::Donation.find_by(id: donation_id)
    unless donation
      Rails.logger.warn("[VzekcVerlosung] Donation #{donation_id} not found")
      next
    end

    # Verify the user is the creator
    unless donation.creator_user_id == user.id
      Rails.logger.warn(
        "[VzekcVerlosung] User #{user.id} is not creator of donation #{donation_id}",
      )
      next
    end

    # Verify the donation is in draft state
    unless donation.draft?
      Rails.logger.warn("[VzekcVerlosung] Donation #{donation_id} is not in draft state")
      next
    end

    # Link the topic to the donation
    donation.update!(topic_id: topic.id)

    # Auto-publish the donation
    donation.publish!
    VzekcVerlosung.notify_new_content("donations")

    Rails.logger.info("Linked donation #{donation.id} to topic #{topic.id} and published")
  end

  # Filter draft donations from topic lists for non-owners
  TopicQuery.add_custom_filter(:donation_state) do |results, topic_query|
    user = topic_query.user

    # Hide draft donation topics from everyone except the topic owner
    results =
      results.where(
        "topics.user_id = ? OR NOT EXISTS (
        SELECT 1 FROM vzekc_verlosung_donations
        WHERE vzekc_verlosung_donations.topic_id = topics.id
        AND vzekc_verlosung_donations.state = 'draft'
      )",
        user&.id || -1,
      )

    results
  end
end
