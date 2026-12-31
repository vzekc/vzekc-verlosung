import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { fn } from "@ember/helper";
import { on } from "@ember/modifier";
import { action } from "@ember/object";
import { service } from "@ember/service";
import avatar from "discourse/helpers/bound-avatar-template";
import icon from "discourse/helpers/d-icon";
import { ajax } from "discourse/lib/ajax";
import { popupAjaxError } from "discourse/lib/ajax-error";
import { eq, gt } from "discourse/truth-helpers";
import I18n, { i18n } from "discourse-i18n";
import RelotteryLink from "./relottery-link";

/**
 * Displays lottery statistics for a user profile
 *
 * @component UserVerlosungenStats
 * @param {Object} user - The user object
 * @param {String} activeTab - Currently active tab
 * @param {Function} onTabChange - Callback when tab changes
 */
export default class UserVerlosungenStats extends Component {
  @service currentUser;
  @service dialog;
  @service packetFulfillment;

  @tracked isLoading = true;
  @tracked stats = null;
  @tracked luck = null;
  @tracked wonPackets = [];
  @tracked lotteriesCreated = [];
  @tracked pickups = [];

  @tracked markAllInProgress = false;

  // Notification logs
  @tracked notificationLogs = [];
  @tracked notificationLogsLoading = false;
  @tracked notificationLogsPage = 1;
  @tracked notificationLogsTotalCount = 0;
  @tracked notificationLogsLoaded = false;

  constructor() {
    super(...arguments);
    this.loadData();

    // Load notifications if tab is already active on initial load
    if (this.activeTab === "notifications") {
      this.loadNotificationLogs();
    }
  }

  /**
   * Get the currently active tab
   *
   * @returns {String} Active tab identifier
   */
  get activeTab() {
    return this.args.activeTab || "stats";
  }

  /**
   * Load user lottery statistics from the API
   */
  async loadData() {
    const username = this.args.user.username;

    try {
      const result = await ajax(`/vzekc-verlosung/users/${username}.json`);
      this.stats = result.stats;
      this.luck = result.luck;
      this.wonPackets = result.won_packets;
      this.lotteriesCreated = result.lotteries_created;
      this.pickups = result.pickups;
    } finally {
      this.isLoading = false;
    }
  }

  /**
   * Switch to a different tab
   *
   * @param {String} tab - Tab identifier
   */
  @action
  switchTab(tab) {
    this.args.onTabChange?.(tab);
    // Load notification logs on first access
    if (tab === "notifications" && !this.notificationLogsLoaded) {
      this.loadNotificationLogs();
    }
  }

  /**
   * Check if current user can view notifications tab
   * Users can only view their own notifications
   *
   * @returns {Boolean} True if user can view notifications
   */
  get canViewNotifications() {
    return (
      this.currentUser &&
      (this.currentUser.id === this.args.user.id || this.currentUser.admin)
    );
  }

  /**
   * Load notification logs for the user
   */
  async loadNotificationLogs() {
    if (!this.canViewNotifications) {
      return;
    }

    this.notificationLogsLoading = true;
    const username = this.args.user.username;

    try {
      const result = await ajax(
        `/vzekc-verlosung/users/${username}/notification-logs.json?page=${this.notificationLogsPage}&per_page=50`
      );
      this.notificationLogs = result.notification_logs;
      this.notificationLogsTotalCount = result.total_count;
      this.notificationLogsLoaded = true;
    } finally {
      this.notificationLogsLoading = false;
    }
  }

  /**
   * Go to previous page of notifications
   */
  @action
  prevNotificationPage() {
    if (this.notificationLogsPage > 1) {
      this.notificationLogsPage = this.notificationLogsPage - 1;
      this.loadNotificationLogs();
    }
  }

  /**
   * Go to next page of notifications
   */
  @action
  nextNotificationPage() {
    const totalPages = Math.ceil(this.notificationLogsTotalCount / 50);
    if (this.notificationLogsPage < totalPages) {
      this.notificationLogsPage = this.notificationLogsPage + 1;
      this.loadNotificationLogs();
    }
  }

  /**
   * Get total pages for notifications
   *
   * @returns {Number} Total pages
   */
  get notificationTotalPages() {
    return Math.ceil(this.notificationLogsTotalCount / 50);
  }

  /**
   * Translate notification type to localized string
   *
   * @param {String} type - Notification type code
   * @returns {String} Translated string
   */
  @action
  translateNotificationType(type) {
    const key = `vzekc_verlosung.admin.notification_logs.types.${type}`;
    const translated = i18n(key);
    return translated === key ? type : translated;
  }

  /**
   * Get CSS class for luck value display
   *
   * @returns {String} CSS class
   */
  get luckClass() {
    if (!this.luck) {
      return "";
    }
    if (this.luck.luck > 0.5) {
      return "luck-positive";
    }
    if (this.luck.luck < -0.5) {
      return "luck-negative";
    }
    return "luck-neutral";
  }

  /**
   * Get label for luck factor
   *
   * @returns {String} Localized label
   */
  get luckLabel() {
    if (!this.luck) {
      return "";
    }
    if (this.luck.luck > 0.5) {
      return i18n("vzekc_verlosung.user_stats.glueckspilz");
    }
    if (this.luck.luck < -0.5) {
      return i18n("vzekc_verlosung.user_stats.pechvogel");
    }
    return i18n("vzekc_verlosung.user_stats.neutral");
  }

  /**
   * Get icon name for luck factor
   *
   * @returns {String} Icon name
   */
  get luckIcon() {
    if (!this.luck) {
      return "minus";
    }
    if (this.luck.luck > 0.5) {
      return "clover";
    }
    if (this.luck.luck < -0.5) {
      return "cloud-rain";
    }
    return "minus";
  }

  /**
   * Check if viewing own profile
   *
   * @returns {Boolean}
   */
  get isOwnProfile() {
    return this.currentUser && this.currentUser.id === this.args.user.id;
  }

  /**
   * Get won packets that can be marked as received
   *
   * @returns {Array}
   */
  get collectablePackets() {
    if (!this.isOwnProfile) {
      return [];
    }
    return this.wonPackets.filter(
      (p) => p.fulfillment_state === "won" || p.fulfillment_state === "shipped"
    );
  }

  /**
   * Whether there are collectable packets
   *
   * @returns {Boolean}
   */
  get hasCollectablePackets() {
    return this.collectablePackets.length > 0;
  }

  /**
   * Check if user has participated in any lotteries
   *
   * @returns {Boolean} True if user has participated
   */
  get hasParticipated() {
    return this.luck && this.luck.participated > 0;
  }

  /**
   * Format a date for display
   *
   * @param {String|Date} dateValue - Date to format
   * @returns {String} Formatted date
   */
  @action
  formatDate(dateValue) {
    if (!dateValue) {
      return "-";
    }
    const date = new Date(dateValue);
    const locale = I18n.locale || "de";
    return date.toLocaleDateString(locale, {
      year: "numeric",
      month: "2-digit",
      day: "2-digit",
    });
  }

  /**
   * Get icon component for fulfillment state
   *
   * @param {Object} packet - Packet object with fulfillment_state and erhaltungsbericht
   * @returns {String} Icon name
   */
  @action
  fulfillmentIcon(packet) {
    const state = packet.fulfillment_state;
    if (state === "completed") {
      return "box";
    }
    const icons = {
      won: "trophy",
      shipped: "truck",
      received: "box",
      completed: "circle-check",
    };
    return icons[state] || "question";
  }

  /**
   * Get localized label for fulfillment state
   *
   * @param {Object} packet - Packet object with fulfillment_state and erhaltungsbericht
   * @returns {String} Localized label
   */
  @action
  fulfillmentLabel(packet) {
    const state = packet.fulfillment_state;
    if (state === "completed") {
      return i18n("vzekc_verlosung.status.received");
    }
    return i18n(`vzekc_verlosung.status.${state}`);
  }

  /**
   * Check if a packet can be marked as received
   *
   * @param {Object} packet
   * @returns {Boolean}
   */
  @action
  isPacketCollectable(packet) {
    return (
      packet.fulfillment_state === "won" ||
      packet.fulfillment_state === "shipped"
    );
  }

  /**
   * Check if a packet needs an Erhaltungsbericht
   *
   * @param {Object} packet
   * @returns {Boolean}
   */
  @action
  needsBerichtForPacket(packet) {
    return (
      packet.erhaltungsbericht_required &&
      !packet.erhaltungsbericht &&
      !this.packetFulfillment.isReportHandedOn(packet) &&
      (packet.fulfillment_state === "received" ||
        packet.fulfillment_state === "completed")
    );
  }

  /**
   * Check if the user can raffle the packet off again
   *
   * @param {Object} packet
   * @returns {Boolean}
   */
  @action
  canRelottery(packet) {
    return (
      this.isOwnProfile &&
      this.packetFulfillment.canRelotteryEntry(
        {
          username: packet.winner_username,
          fulfillment_state: packet.fulfillment_state,
          relottery_running: packet.relottery_running,
        },
        { isAbholerpaket: packet.abholerpaket }
      )
    );
  }

  @action
  openRelotteryForm(packet) {
    this.packetFulfillment.openRelotteryForm(packet.post_id);
  }

  /**
   * Check if the user can write a voluntary Erhaltungsbericht for a packet
   * whose lottery owner did not ask for one
   *
   * @param {Object} packet
   * @returns {Boolean}
   */
  @action
  canWriteOptionalBericht(packet) {
    return (
      this.isOwnProfile &&
      !packet.erhaltungsbericht_required &&
      !packet.erhaltungsbericht &&
      !this.packetFulfillment.isReportHandedOn(packet) &&
      (packet.fulfillment_state === "received" ||
        packet.fulfillment_state === "completed")
    );
  }

  /**
   * Check if the user can pause the Erhaltungsbericht reminders for a packet
   *
   * @param {Object} packet
   * @returns {Boolean}
   */
  @action
  canPauseReminders(packet) {
    return (
      this.isOwnProfile &&
      packet.can_silence_report_reminders &&
      !packet.report_reminders_silenced_until
    );
  }

  /**
   * Check if the user can resume paused Erhaltungsbericht reminders
   *
   * @param {Object} packet
   * @returns {Boolean}
   */
  @action
  canResumeReminders(packet) {
    return (
      this.isOwnProfile &&
      packet.erhaltungsbericht_required &&
      !!packet.report_reminders_silenced_until &&
      !packet.erhaltungsbericht
    );
  }

  /**
   * Pause Erhaltungsbericht reminders for a packet after confirmation
   *
   * @param {Object} packet
   */
  @action
  async pauseReminders(packet) {
    const confirmed = await this.dialog.confirm({
      message: i18n("vzekc_verlosung.user_stats.pause_reminders_confirm", {
        date: this.formatDate(packet.report_reminder_silence_deadline),
      }),
      didConfirm: () => true,
      didCancel: () => false,
    });

    if (confirmed) {
      await this.setRemindersSilenced(packet, true);
    }
  }

  /**
   * Resume paused Erhaltungsbericht reminders for a packet
   *
   * @param {Object} packet
   */
  @action
  async resumeReminders(packet) {
    await this.setRemindersSilenced(packet, false);
  }

  /**
   * Store the reminder pause state of a packet on the server
   *
   * @param {Object} packet
   * @param {Boolean} silenced
   */
  async setRemindersSilenced(packet, silenced) {
    try {
      const result = await ajax(
        `/vzekc-verlosung/packets/${packet.post_id}/erhaltungsbericht-reminders`,
        { type: "PUT", data: { silenced } }
      );

      this.wonPackets = this.wonPackets.map((p) =>
        p === packet
          ? {
              ...p,
              report_reminders_silenced_until: result.silenced_until,
              can_silence_report_reminders: result.can_silence,
            }
          : p
      );
    } catch (error) {
      popupAjaxError(error);
    }
  }

  /**
   * Mark a single packet as received
   *
   * @param {Object} packet
   */
  @action
  async markAsReceived(packet) {
    const entry = {
      username: packet.winner_username,
      instance_number: packet.instance_number,
      fulfillment_state: packet.fulfillment_state,
    };

    const result = await this.packetFulfillment.markEntryAsCollected(
      packet.post_id,
      entry,
      { packetTitle: packet.title }
    );

    if (result) {
      this.wonPackets = this.wonPackets.map((p) =>
        p === packet
          ? {
              ...p,
              fulfillment_state: "received",
              collected_at: new Date().toISOString(),
            }
          : p
      );
    }
  }

  /**
   * Mark all collectable packets as received
   */
  @action
  async markAllAsReceived() {
    const collectable = this.collectablePackets;
    if (!collectable.length) {
      return;
    }

    const confirmed = await this.dialog.confirm({
      message: i18n("vzekc_verlosung.user_stats.mark_all_confirm", {
        count: collectable.length,
      }),
      didConfirm: () => true,
      didCancel: () => false,
    });

    if (!confirmed) {
      return;
    }

    this.markAllInProgress = true;

    for (const packet of collectable) {
      try {
        await ajax(
          `/vzekc-verlosung/packets/${packet.post_id}/mark-collected`,
          {
            type: "POST",
            data: { instance_number: packet.instance_number },
          }
        );

        this.wonPackets = this.wonPackets.map((p) =>
          p === packet
            ? {
                ...p,
                fulfillment_state: "received",
                collected_at: new Date().toISOString(),
              }
            : p
        );
      } catch (error) {
        popupAjaxError(error);
        break;
      }
    }

    this.markAllInProgress = false;
  }

  /**
   * Open composer to write Erhaltungsbericht for a packet
   *
   * @param {Object} packet
   */
  @action
  writeErhaltungsbericht(packet) {
    const entry = {
      username: packet.winner_username,
      instance_number: packet.instance_number,
      fulfillment_state: packet.fulfillment_state,
      erhaltungsbericht_topic_id: packet.erhaltungsbericht?.id,
    };

    const post = {
      id: packet.post_id,
      post_number: packet.post_number,
      topic: { title: packet.lottery.title },
      topic_id: packet.lottery.id,
    };

    this.packetFulfillment.createErhaltungsbericht(entry, {
      post,
      packetTitle: packet.title,
    });
  }

  <template>
    <div class="user-verlosungen-stats">
      {{#if this.isLoading}}
        <div class="loading-container">
          {{icon "spinner" class="fa-spin"}}
          {{i18n "loading"}}
        </div>
      {{else}}
        <div class="stats-tabs">
          <button
            type="button"
            class="btn btn-flat {{if (eq this.activeTab 'stats') 'active'}}"
            {{on "click" (fn this.switchTab "stats")}}
          >
            {{icon "chart-bar"}}
            {{i18n "vzekc_verlosung.user_stats.tabs.stats"}}
          </button>
          <button
            type="button"
            class="btn btn-flat {{if (eq this.activeTab 'pickups') 'active'}}"
            {{on "click" (fn this.switchTab "pickups")}}
          >
            {{icon "box-archive"}}
            {{i18n "vzekc_verlosung.user_stats.tabs.pickups"}}
          </button>
          <button
            type="button"
            class="btn btn-flat {{if (eq this.activeTab 'created') 'active'}}"
            {{on "click" (fn this.switchTab "created")}}
          >
            {{icon "gift"}}
            {{i18n "vzekc_verlosung.user_stats.tabs.created"}}
          </button>
          <button
            type="button"
            class="btn btn-flat {{if (eq this.activeTab 'won') 'active'}}"
            {{on "click" (fn this.switchTab "won")}}
          >
            {{icon "trophy"}}
            {{i18n "vzekc_verlosung.user_stats.tabs.won"}}
          </button>
          {{#if this.canViewNotifications}}
            <button
              type="button"
              class="btn btn-flat
                {{if (eq this.activeTab 'notifications') 'active'}}"
              {{on "click" (fn this.switchTab "notifications")}}
            >
              {{icon "bell"}}
              {{i18n "vzekc_verlosung.user_stats.tabs.notifications"}}
            </button>
          {{/if}}
        </div>

        {{#if (eq this.activeTab "stats")}}
          <div class="stats-overview">
            <div class="stats-cards">
              <div class="stat-card">
                <div class="stat-icon">{{icon "dice"}}</div>
                <div class="stat-content">
                  <div class="stat-value">{{this.stats.tickets_count}}</div>
                  <div class="stat-label">{{i18n
                      "vzekc_verlosung.user_stats.tickets_drawn"
                      count=this.stats.tickets_count
                    }}</div>
                </div>
              </div>

              <div class="stat-card">
                <div class="stat-icon">{{icon "trophy"}}</div>
                <div class="stat-content">
                  <div class="stat-value">{{this.stats.packets_won}}</div>
                  <div class="stat-label">{{i18n
                      "vzekc_verlosung.user_stats.packets_won"
                      count=this.stats.packets_won
                    }}</div>
                </div>
              </div>

              <div class="stat-card">
                <div class="stat-icon">{{icon "file-lines"}}</div>
                <div class="stat-content">
                  <div class="stat-value">{{this.stats.berichte_count}}</div>
                  <div class="stat-label">{{i18n
                      "vzekc_verlosung.user_stats.berichte_written"
                      count=this.stats.berichte_count
                    }}</div>
                </div>
              </div>
            </div>

            {{#if this.hasParticipated}}
              <div class="luck-section">
                <h3>{{i18n "vzekc_verlosung.user_stats.luck_factor"}}</h3>
                <div class="luck-display {{this.luckClass}}">
                  <div class="luck-badge">
                    {{icon this.luckIcon}}
                    <span class="luck-label">{{this.luckLabel}}</span>
                  </div>
                  <div class="luck-details">
                    <div class="luck-stat">
                      <span class="luck-stat-label">{{i18n
                          "vzekc_verlosung.user_stats.participated"
                        }}</span>
                      <span
                        class="luck-stat-value"
                      >{{this.luck.participated}}</span>
                    </div>
                    <div class="luck-stat">
                      <span class="luck-stat-label">{{i18n
                          "vzekc_verlosung.user_stats.expected_wins"
                        }}</span>
                      <span
                        class="luck-stat-value"
                      >{{this.luck.expected}}</span>
                    </div>
                    <div class="luck-stat">
                      <span class="luck-stat-label">{{i18n
                          "vzekc_verlosung.user_stats.actual_wins"
                        }}</span>
                      <span class="luck-stat-value">{{this.luck.wins}}</span>
                    </div>
                    <div class="luck-stat luck-factor">
                      <span class="luck-stat-label">{{i18n
                          "vzekc_verlosung.user_stats.luck_value"
                        }}</span>
                      <span class="luck-stat-value {{this.luckClass}}">
                        {{#if (gt this.luck.luck 0)}}+{{/if}}{{this.luck.luck}}
                      </span>
                    </div>
                  </div>
                </div>
              </div>
            {{/if}}
          </div>
        {{/if}}

        {{#if (eq this.activeTab "won")}}
          <div class="won-packets-list">
            {{#if this.wonPackets.length}}
              {{#if this.hasCollectablePackets}}
                <div class="won-packets-actions">
                  <button
                    type="button"
                    class="btn btn-primary mark-all-received"
                    disabled={{this.markAllInProgress}}
                    {{on "click" this.markAllAsReceived}}
                  >
                    {{#if this.markAllInProgress}}
                      {{icon "spinner" class="fa-spin"}}
                      {{i18n "vzekc_verlosung.user_stats.marking_all"}}
                    {{else}}
                      {{icon "check"}}
                      {{i18n "vzekc_verlosung.user_stats.mark_all_received"}}
                    {{/if}}
                  </button>
                </div>
              {{/if}}
              <table class="user-verlosungen-table">
                <thead>
                  <tr>
                    <th>{{i18n "vzekc_verlosung.user_stats.table.packet"}}</th>
                    <th>{{i18n "vzekc_verlosung.user_stats.table.won_at"}}</th>
                    <th>{{i18n "vzekc_verlosung.user_stats.table.status"}}</th>
                    <th>{{i18n "vzekc_verlosung.user_stats.table.bericht"}}</th>
                    {{#if this.isOwnProfile}}
                      <th>{{i18n
                          "vzekc_verlosung.user_stats.table.actions"
                        }}</th>
                    {{/if}}
                  </tr>
                </thead>
                <tbody>
                  {{#each this.wonPackets as |packet|}}
                    <tr>
                      <td>
                        <a href={{packet.url}} class="packet-link">
                          {{packet.title}}
                          {{#if (gt packet.quantity 1)}}
                            <span
                              class="instance-number"
                            >(#{{packet.instance_number}})</span>
                          {{/if}}
                        </a>
                      </td>
                      <td>{{this.formatDate packet.won_at}}</td>
                      <td class="status-cell">
                        <span
                          class="fulfillment-status fulfillment-{{packet.fulfillment_state}}"
                        >
                          {{icon (this.fulfillmentIcon packet)}}
                          {{this.fulfillmentLabel packet}}
                        </span>
                      </td>
                      <td class="status-cell">
                        {{#if packet.erhaltungsbericht}}
                          <a
                            href={{packet.erhaltungsbericht.url}}
                            class="bericht-link"
                          >
                            {{icon "file-lines"}}
                          </a>
                          <RelotteryLink @url={{packet.relottery_url}} />
                        {{else if packet.relottery_url}}
                          <RelotteryLink @url={{packet.relottery_url}} />
                        {{else if packet.erhaltungsbericht_required}}
                          <span class="status-pending">{{icon "minus"}}</span>
                          {{#if packet.report_reminders_silenced_until}}
                            <span
                              class="reminders-paused"
                              title={{i18n
                                "vzekc_verlosung.user_stats.reminders_paused_until"
                                date=(this.formatDate
                                  packet.report_reminders_silenced_until
                                )
                              }}
                            >{{icon "pause"}}</span>
                          {{/if}}
                        {{else if (this.canWriteOptionalBericht packet)}}
                          <button
                            type="button"
                            class="btn btn-flat btn-small optional-bericht-btn"
                            title={{i18n
                              "vzekc_verlosung.user_stats.write_optional_bericht"
                            }}
                            {{on
                              "click"
                              (fn this.writeErhaltungsbericht packet)
                            }}
                          >
                            {{icon "plus"}}
                          </button>
                        {{else}}
                          <span class="status-na">-</span>
                        {{/if}}
                      </td>
                      {{#if this.isOwnProfile}}
                        <td class="actions-cell">
                          {{#if (this.isPacketCollectable packet)}}
                            <button
                              type="button"
                              class="btn btn-small btn-primary mark-received-btn"
                              {{on "click" (fn this.markAsReceived packet)}}
                            >
                              {{icon "check"}}
                              {{i18n
                                "vzekc_verlosung.user_stats.mark_received_button"
                              }}
                            </button>
                          {{/if}}
                          {{#if (this.needsBerichtForPacket packet)}}
                            <button
                              type="button"
                              class="btn btn-small write-bericht-btn"
                              {{on
                                "click"
                                (fn this.writeErhaltungsbericht packet)
                              }}
                            >
                              {{icon "file-lines"}}
                              {{i18n
                                "vzekc_verlosung.user_stats.write_bericht_button"
                              }}
                            </button>
                          {{/if}}
                          {{#if (this.canRelottery packet)}}
                            <button
                              type="button"
                              class="btn btn-small btn-default relottery-button"
                              title={{i18n
                                "vzekc_verlosung.relottery.button_title"
                              }}
                              {{on "click" (fn this.openRelotteryForm packet)}}
                            >
                              {{icon "ticket"}}
                              {{i18n "vzekc_verlosung.relottery.button"}}
                            </button>
                          {{/if}}
                          {{#if (this.canResumeReminders packet)}}
                            <button
                              type="button"
                              class="btn btn-small btn-default resume-reminders-btn"
                              title={{i18n
                                "vzekc_verlosung.user_stats.reminders_paused_until"
                                date=(this.formatDate
                                  packet.report_reminders_silenced_until
                                )
                              }}
                              {{on "click" (fn this.resumeReminders packet)}}
                            >
                              {{icon "play"}}
                              {{i18n
                                "vzekc_verlosung.user_stats.resume_reminders_button"
                              }}
                            </button>
                          {{else if (this.canPauseReminders packet)}}
                            <button
                              type="button"
                              class="btn btn-small btn-default pause-reminders-btn"
                              {{on "click" (fn this.pauseReminders packet)}}
                            >
                              {{icon "pause"}}
                              {{i18n
                                "vzekc_verlosung.user_stats.pause_reminders_button"
                              }}
                            </button>
                          {{/if}}
                        </td>
                      {{/if}}
                    </tr>
                  {{/each}}
                </tbody>
              </table>
            {{else}}
              <div class="empty-state">
                {{icon "trophy"}}
                <p>{{i18n "vzekc_verlosung.user_stats.no_wins"}}</p>
              </div>
            {{/if}}
          </div>
        {{/if}}

        {{#if (eq this.activeTab "created")}}
          <div class="lotteries-created-list">
            {{#if this.lotteriesCreated.length}}
              <table class="user-verlosungen-table">
                <thead>
                  <tr>
                    <th>{{i18n "vzekc_verlosung.user_stats.table.lottery"}}</th>
                    <th>{{i18n "vzekc_verlosung.user_stats.table.ended"}}</th>
                    <th>{{i18n "vzekc_verlosung.user_stats.table.packets"}}</th>
                    <th>{{i18n
                        "vzekc_verlosung.user_stats.table.participants"
                      }}</th>
                  </tr>
                </thead>
                <tbody>
                  {{#each this.lotteriesCreated as |lottery|}}
                    <tr>
                      <td>
                        <a href={{lottery.url}} class="lottery-link">
                          {{lottery.title}}
                        </a>
                      </td>
                      <td>{{this.formatDate lottery.ends_at}}</td>
                      <td>{{lottery.packet_count}}</td>
                      <td>{{lottery.participant_count}}</td>
                    </tr>
                  {{/each}}
                </tbody>
              </table>
            {{else}}
              <div class="empty-state">
                {{icon "gift"}}
                <p>{{i18n "vzekc_verlosung.user_stats.no_lotteries"}}</p>
              </div>
            {{/if}}
          </div>
        {{/if}}

        {{#if (eq this.activeTab "pickups")}}
          <div class="pickups-list">
            {{#if this.pickups.length}}
              <table class="user-verlosungen-table">
                <thead>
                  <tr>
                    <th>{{i18n
                        "vzekc_verlosung.user_stats.table.donation"
                      }}</th>
                    <th>{{i18n
                        "vzekc_verlosung.user_stats.table.picked_up_at"
                      }}</th>
                    <th>{{i18n "vzekc_verlosung.user_stats.table.outcome"}}</th>
                  </tr>
                </thead>
                <tbody>
                  {{#each this.pickups as |pickup|}}
                    <tr>
                      <td>
                        <a href={{pickup.donation.url}} class="donation-link">
                          {{pickup.donation.title}}
                        </a>
                      </td>
                      <td>{{this.formatDate pickup.picked_up_at}}</td>
                      <td>
                        {{#if pickup.outcome}}
                          {{#if (eq pickup.outcome.type "lottery")}}
                            <a href={{pickup.outcome.url}} class="outcome-link">
                              {{icon "gift"}}
                              {{i18n
                                "vzekc_verlosung.user_stats.outcome_lottery"
                              }}
                            </a>
                          {{else if (eq pickup.outcome.type "onsite_lottery")}}
                            <span class="outcome-link">
                              {{icon "calendar-check"}}
                              {{i18n
                                "vzekc_verlosung.user_stats.outcome_onsite_lottery"
                              }}:
                              {{pickup.outcome.name}}
                            </span>
                          {{else}}
                            <a href={{pickup.outcome.url}} class="outcome-link">
                              {{icon "file-lines"}}
                              {{i18n
                                "vzekc_verlosung.user_stats.outcome_bericht"
                              }}
                            </a>
                          {{/if}}
                        {{else}}
                          <span class="status-pending">
                            {{icon "clock"}}
                            {{i18n
                              "vzekc_verlosung.user_stats.outcome_pending"
                            }}
                          </span>
                        {{/if}}
                      </td>
                    </tr>
                  {{/each}}
                </tbody>
              </table>
            {{else}}
              <div class="empty-state">
                {{icon "box-archive"}}
                <p>{{i18n "vzekc_verlosung.user_stats.no_pickups"}}</p>
              </div>
            {{/if}}
          </div>
        {{/if}}

        {{#if (eq this.activeTab "notifications")}}
          <div class="notifications-list">
            {{#if this.notificationLogsLoading}}
              <div class="loading-container">
                {{icon "spinner" class="fa-spin"}}
                {{i18n "loading"}}
              </div>
            {{else if this.notificationLogs.length}}
              <table class="user-verlosungen-table notification-logs-table">
                <thead>
                  <tr>
                    <th>{{i18n
                        "vzekc_verlosung.user_stats.notifications.table.date"
                      }}</th>
                    <th>{{i18n
                        "vzekc_verlosung.user_stats.notifications.table.type"
                      }}</th>
                    <th>{{i18n
                        "vzekc_verlosung.user_stats.notifications.table.method"
                      }}</th>
                    <th>{{i18n
                        "vzekc_verlosung.user_stats.notifications.table.recipient"
                      }}</th>
                    <th>{{i18n
                        "vzekc_verlosung.user_stats.notifications.table.context"
                      }}</th>
                    <th>{{i18n
                        "vzekc_verlosung.user_stats.notifications.table.status"
                      }}</th>
                  </tr>
                </thead>
                <tbody>
                  {{#each this.notificationLogs as |entry|}}
                    <tr
                      class={{if
                        entry.success
                        "status-success"
                        "status-failed"
                      }}
                    >
                      <td>{{this.formatDate entry.created_at}}</td>
                      <td>
                        <span
                          class="notification-type-badge"
                          title={{entry.notification_type}}
                        >{{this.translateNotificationType
                            entry.notification_type
                          }}</span>
                      </td>
                      <td>
                        {{#if (eq entry.delivery_method "in_app")}}
                          {{icon "bell"}}
                        {{else}}
                          {{icon "envelope"}}
                        {{/if}}
                      </td>
                      <td>
                        {{#if entry.recipient}}
                          <a
                            href="/u/{{entry.recipient.username}}"
                            class="recipient-link"
                          >
                            {{avatar entry.recipient.avatar_template "tiny"}}
                            {{entry.recipient.username}}
                          </a>
                        {{/if}}
                      </td>
                      <td>
                        {{#if entry.lottery}}
                          <a href={{entry.lottery.url}} class="context-link">
                            {{icon "gift"}}
                            {{entry.lottery.title}}
                          </a>
                          {{#if entry.packet}}
                            <span class="context-packet">
                              {{icon "box"}}
                              {{entry.packet.title}}
                            </span>
                          {{/if}}
                        {{else if entry.donation}}
                          <a href={{entry.donation.url}} class="context-link">
                            {{icon "hand-holding-heart"}}
                            {{entry.donation.title}}
                          </a>
                        {{else}}
                          -
                        {{/if}}
                      </td>
                      <td class="status-cell">
                        {{#if entry.success}}
                          <span class="status-yes">{{icon "check"}}</span>
                        {{else}}
                          <span
                            class="status-no"
                            title={{entry.error_message}}
                          >{{icon "times"}}</span>
                        {{/if}}
                      </td>
                    </tr>
                  {{/each}}
                </tbody>
              </table>

              {{#if (gt this.notificationTotalPages 1)}}
                <div class="pagination-controls">
                  <button
                    type="button"
                    class="btn btn-default"
                    disabled={{eq this.notificationLogsPage 1}}
                    {{on "click" this.prevNotificationPage}}
                  >
                    {{icon "angle-left"}}
                  </button>
                  <span class="page-info">
                    {{i18n
                      "vzekc_verlosung.user_stats.notifications.pagination.page"
                      current=this.notificationLogsPage
                      total=this.notificationTotalPages
                    }}
                  </span>
                  <button
                    type="button"
                    class="btn btn-default"
                    disabled={{eq
                      this.notificationLogsPage
                      this.notificationTotalPages
                    }}
                    {{on "click" this.nextNotificationPage}}
                  >
                    {{icon "angle-right"}}
                  </button>
                </div>
              {{/if}}
            {{else}}
              <div class="empty-state">
                {{icon "bell-slash"}}
                <p>{{i18n
                    "vzekc_verlosung.user_stats.notifications.no_notifications"
                  }}</p>
              </div>
            {{/if}}
          </div>
        {{/if}}
      {{/if}}
    </div>
  </template>
}
