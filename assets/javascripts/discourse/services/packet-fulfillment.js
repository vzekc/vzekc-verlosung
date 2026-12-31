import Service, { service } from "@ember/service";
import { ajax } from "discourse/lib/ajax";
import { popupAjaxError } from "discourse/lib/ajax-error";
import Composer from "discourse/models/composer";
import I18n, { i18n } from "discourse-i18n";
import MarkShippedModal from "../components/modal/mark-shipped-modal";
import TransferPacketModal from "../components/modal/transfer-packet-modal";

/**
 * Service for packet fulfillment actions and permission checks.
 * Shared between lottery-widget and lottery-intro-summary.
 *
 * @service packetFulfillment
 */
export default class PacketFulfillmentService extends Service {
  @service dialog;
  @service modal;
  @service currentUser;
  @service siteSettings;
  @service composer;
  @service router;

  /**
   * Check if a winner entry can be collected (state is "won" or "shipped")
   *
   * @param {Object} winnerEntry
   * @returns {boolean}
   */
  isCollectable(winnerEntry) {
    return (
      winnerEntry?.fulfillment_state === "won" ||
      winnerEntry?.fulfillment_state === "shipped"
    );
  }

  /**
   * Check if a winner entry can be shipped (state is "won")
   *
   * @param {Object} winnerEntry
   * @returns {boolean}
   */
  isShippable(winnerEntry) {
    return winnerEntry?.fulfillment_state === "won";
  }

  /**
   * Check if a winner entry can be marked as collected.
   * Either the current user is that winner, or they are the lottery owner.
   *
   * @param {Object} winnerEntry
   * @param {Object} opts
   * @param {boolean} opts.isLotteryOwner
   * @param {boolean} opts.isActionInProgress
   * @returns {boolean}
   */
  canMarkEntryAsCollected(
    winnerEntry,
    { isLotteryOwner = false, isActionInProgress = false } = {}
  ) {
    if (!winnerEntry || !this.isCollectable(winnerEntry)) {
      return false;
    }
    if (isActionInProgress) {
      return false;
    }
    if (isLotteryOwner) {
      return true;
    }
    return (
      this.currentUser && winnerEntry.username === this.currentUser.username
    );
  }

  /**
   * Check if current user is this specific winner and can mark as collected.
   * Used to show "Erhalten" button only to the winner themselves.
   *
   * @param {Object} winnerEntry
   * @param {Object} opts
   * @param {boolean} opts.isActionInProgress
   * @returns {boolean}
   */
  canWinnerMarkAsCollected(winnerEntry, { isActionInProgress = false } = {}) {
    if (!winnerEntry || !this.isCollectable(winnerEntry)) {
      return false;
    }
    if (isActionInProgress) {
      return false;
    }
    return (
      this.currentUser && winnerEntry.username === this.currentUser.username
    );
  }

  /**
   * Check if current user (lottery owner) can mark a winner entry as shipped.
   * Only the lottery owner can mark entries as shipped, and not if they are that winner.
   *
   * @param {Object} winnerEntry
   * @param {Object} opts
   * @param {boolean} opts.isLotteryOwner
   * @param {boolean} opts.isActionInProgress
   * @returns {boolean}
   */
  canMarkEntryAsShipped(
    winnerEntry,
    { isLotteryOwner = false, isActionInProgress = false } = {}
  ) {
    if (!winnerEntry || !this.isShippable(winnerEntry)) {
      return false;
    }
    if (isActionInProgress) {
      return false;
    }
    if (!isLotteryOwner) {
      return false;
    }
    const isThisWinner =
      this.currentUser && winnerEntry.username === this.currentUser.username;
    return !isThisWinner;
  }

  /**
   * Check if a winner entry can be marked as unclaimed (state is "won" or "shipped"
   * and at least 4 weeks have passed since drawing)
   *
   * @param {Object} winnerEntry
   * @param {string} drawnAt - ISO date string of when the lottery was drawn
   * @returns {boolean}
   */
  isUnclaimable(winnerEntry, drawnAt) {
    if (!winnerEntry || !drawnAt) {
      return false;
    }
    if (
      winnerEntry.fulfillment_state !== "won" &&
      winnerEntry.fulfillment_state !== "shipped"
    ) {
      return false;
    }
    const fourWeeksMs = 4 * 7 * 24 * 60 * 60 * 1000;
    return new Date(drawnAt).getTime() + fourWeeksMs <= Date.now();
  }

  /**
   * Check if current user (lottery owner) can mark a winner entry as unclaimed.
   *
   * @param {Object} winnerEntry
   * @param {Object} opts
   * @param {boolean} opts.isLotteryOwner
   * @param {boolean} opts.isActionInProgress
   * @param {string} opts.drawnAt - ISO date string
   * @returns {boolean}
   */
  canMarkEntryAsUnclaimed(
    winnerEntry,
    { isLotteryOwner = false, isActionInProgress = false, drawnAt = null } = {}
  ) {
    if (!winnerEntry || !this.isUnclaimable(winnerEntry, drawnAt)) {
      return false;
    }
    if (isActionInProgress) {
      return false;
    }
    return isLotteryOwner;
  }

  /**
   * Mark a specific winner entry as unclaimed (with confirmation dialog)
   *
   * @param {number} postId
   * @param {Object} entry - The winner entry
   * @param {Object} opts
   * @param {string} opts.packetTitle
   * @returns {Promise<Object|null>} API response or null if cancelled/failed
   */
  async markEntryAsUnclaimed(postId, entry, { packetTitle } = {}) {
    if (!entry) {
      return null;
    }

    const confirmed = await this.dialog.confirm({
      message: i18n("vzekc_verlosung.unclaimed.confirm_message", {
        winner: entry.username,
        packet: packetTitle,
      }),
      didConfirm: () => true,
      didCancel: () => false,
    });

    if (!confirmed) {
      return null;
    }

    try {
      return await ajax(`/vzekc-verlosung/packets/${postId}/mark-unclaimed`, {
        type: "POST",
        data: { instance_number: entry.instance_number },
      });
    } catch (error) {
      popupAjaxError(error);
      return null;
    }
  }

  /**
   * Check if current user can create Erhaltungsbericht for a specific winner entry
   *
   * @param {Object} winnerEntry
   * @param {Object} opts
   * @param {boolean} opts.isAbholerpaket
   * @param {boolean} opts.erhaltungsberichtRequired
   * @returns {boolean}
   */
  canCreateErhaltungsberichtForEntry(
    winnerEntry,
    { isAbholerpaket = false, erhaltungsberichtRequired = true } = {}
  ) {
    if (!winnerEntry) {
      return false;
    }
    if (
      !this.currentUser ||
      winnerEntry.username !== this.currentUser.username
    ) {
      return false;
    }
    if (!erhaltungsberichtRequired) {
      return false;
    }
    if (winnerEntry.erhaltungsbericht_topic_id) {
      return false;
    }
    if (this.isReportHandedOn(winnerEntry)) {
      return false;
    }
    if (isAbholerpaket) {
      return true;
    }
    return (
      winnerEntry.fulfillment_state === "received" ||
      winnerEntry.fulfillment_state === "completed"
    );
  }

  /**
   * Mark a specific winner entry as collected (with confirmation dialog)
   *
   * @param {number} postId
   * @param {Object} entry - The winner entry
   * @param {Object} opts
   * @param {string} opts.packetTitle
   * @returns {Promise<Object|null>} API response or null if cancelled/failed
   */
  async markEntryAsCollected(postId, entry, { packetTitle } = {}) {
    if (!entry) {
      return null;
    }

    const confirmed = await this.dialog.confirm({
      message: i18n("vzekc_verlosung.collection.confirm_message", {
        winner: entry.username,
        packet: packetTitle,
      }),
      didConfirm: () => true,
      didCancel: () => false,
    });

    if (!confirmed) {
      return null;
    }

    try {
      return await ajax(`/vzekc-verlosung/packets/${postId}/mark-collected`, {
        type: "POST",
        data: { instance_number: entry.instance_number },
      });
    } catch (error) {
      popupAjaxError(error);
      return null;
    }
  }

  /**
   * Mark a specific winner entry as shipped (with tracking info modal).
   *
   * @param {number} postId
   * @param {Object} entry - The winner entry
   * @param {Object} opts
   * @param {string} opts.packetTitle
   * @param {Function} opts.onComplete - Called once with the API result, or null
   *   when the modal was dismissed or the request failed
   */
  async markEntryAsShipped(postId, entry, { packetTitle, onComplete } = {}) {
    if (!entry) {
      return;
    }

    const closeData = await this.modal.show(MarkShippedModal, {
      model: { winnerUsername: entry.username, packetTitle },
    });

    if (!closeData?.confirmed) {
      onComplete?.(null);
      return;
    }

    let result = null;
    try {
      result = await ajax(`/vzekc-verlosung/packets/${postId}/mark-shipped`, {
        type: "POST",
        data: {
          instance_number: entry.instance_number,
          tracking_info: closeData.trackingInfo || null,
        },
      });
    } catch (error) {
      popupAjaxError(error);
    }
    onComplete?.(result);
  }

  /**
   * Check if the Erhaltungsbericht is up to the winner of the packet's new
   * lottery. It falls back to this winner when that lottery had no participants.
   *
   * @param {Object} winnerEntry
   * @returns {boolean}
   */
  isReportHandedOn(winnerEntry) {
    return (
      !!winnerEntry?.relottery_url &&
      winnerEntry.fulfillment_state === "completed"
    );
  }

  /**
   * Check if the current user can raffle off a packet they won
   *
   * @param {Object} winnerEntry
   * @param {Object} opts
   * @param {boolean} opts.isAbholerpaket
   * @returns {boolean}
   */
  canRelotteryEntry(winnerEntry, { isAbholerpaket = false } = {}) {
    return (
      !!winnerEntry &&
      !isAbholerpaket &&
      winnerEntry.username === this.currentUser?.username &&
      ["received", "completed"].includes(winnerEntry.fulfillment_state) &&
      !winnerEntry.relottery_running
    );
  }

  /**
   * Open the lottery form prefilled with a won packet
   *
   * @param {number} postId - Post ID of the packet
   */
  openRelotteryForm(postId) {
    this.router.transitionTo("newLottery", {
      queryParams: { relottery_post_id: postId },
    });
  }

  /**
   * Check if the lottery owner can pass a won packet on to another member
   *
   * @param {Object} winnerEntry
   * @param {Object} opts
   * @param {boolean} opts.isLotteryOwner
   * @param {boolean} opts.isActionInProgress
   * @param {boolean} opts.isAbholerpaket
   * @returns {boolean}
   */
  canTransferEntry(
    winnerEntry,
    {
      isLotteryOwner = false,
      isActionInProgress = false,
      isAbholerpaket = false,
    } = {}
  ) {
    return (
      isLotteryOwner &&
      !isActionInProgress &&
      !isAbholerpaket &&
      winnerEntry?.fulfillment_state === "won"
    );
  }

  /**
   * Pass a won packet on to another member (with recipient and reason modal)
   *
   * @param {number} postId
   * @param {Object} entry - The winner entry
   * @param {Object} opts
   * @param {string} opts.packetTitle
   * @returns {Promise<Object|null>} API response or null if dismissed
   */
  async transferEntry(postId, entry, { packetTitle } = {}) {
    const result = await this.modal.show(TransferPacketModal, {
      model: {
        postId,
        instanceNumber: entry.instance_number,
        winnerUsername: entry.username,
        packetTitle,
      },
    });
    return result?.winners ? result : null;
  }

  /**
   * Mark a specific winner entry as handed over (with confirmation dialog)
   *
   * @param {number} postId
   * @param {Object} entry - The winner entry
   * @param {Object} opts
   * @param {string} opts.packetTitle
   * @returns {Promise<Object|null>} API response or null if cancelled/failed
   */
  async markEntryAsHandedOver(postId, entry, { packetTitle } = {}) {
    if (!entry) {
      return null;
    }

    const confirmed = await this.dialog.confirm({
      message: i18n("vzekc_verlosung.handover.confirm_message", {
        winner: entry.username,
        packet: packetTitle,
      }),
      didConfirm: () => true,
      didCancel: () => false,
    });

    if (!confirmed) {
      return null;
    }

    try {
      return await ajax(`/vzekc-verlosung/packets/${postId}/mark-handed-over`, {
        type: "POST",
        data: { instance_number: entry.instance_number },
      });
    } catch (error) {
      popupAjaxError(error);
      return null;
    }
  }

  /**
   * Toggle notifications silenced for a packet
   *
   * @param {number} postId
   * @returns {Promise<Object|null>} API response or null on failure
   */
  async toggleNotifications(postId) {
    try {
      return await ajax(
        `/vzekc-verlosung/packets/${postId}/toggle-notifications`,
        { type: "PUT" }
      );
    } catch (error) {
      popupAjaxError(error);
      return null;
    }
  }

  /**
   * Set erhaltungsbericht_required flag on a packet (pre-draw only)
   *
   * @param {number} postId
   * @param {boolean} required
   * @returns {Promise<Object|null>} API response or null on failure
   */
  async setErhaltungsberichtRequired(postId, required) {
    try {
      return await ajax(
        `/vzekc-verlosung/packets/${postId}/erhaltungsbericht-required`,
        { type: "PUT", data: { required } }
      );
    } catch (error) {
      popupAjaxError(error);
      return null;
    }
  }

  /**
   * Open composer to create Erhaltungsbericht for a winner entry
   *
   * @param {Object} entry - The winner entry
   * @param {Object} opts
   * @param {Object} opts.post - The packet post
   * @param {string} opts.packetTitle
   */
  createErhaltungsbericht(entry, { post, packetTitle }) {
    if (!entry) {
      return;
    }

    const categoryId = parseInt(
      this.siteSettings.vzekc_verlosung_erhaltungsberichte_category_id,
      10
    );

    if (!categoryId) {
      this.dialog.alert(
        i18n("vzekc_verlosung.erhaltungsbericht.category_not_configured")
      );
      return;
    }

    const title = packetTitle || `Paket #${post.post_number}`;
    const lotteryTitle = post.topic.title;

    this.openErhaltungsberichtComposer({
      categoryId,
      title: `${title} aus ${lotteryTitle}`,
      template: this.siteSettings.vzekc_verlosung_erhaltungsbericht_template,
      packetPostId: post.id,
      packetTopicId: post.topic_id,
      instanceNumber: entry.instance_number,
    });
  }

  /**
   * Open the composer prefilled for an Erhaltungsbericht
   *
   * @param {Object} opts
   * @param {number} opts.categoryId - Erhaltungsberichte category
   * @param {string} opts.title - Topic title
   * @param {string} opts.template - Prefilled body
   * @param {number} opts.packetPostId - Post ID of the packet
   * @param {number} opts.packetTopicId - Topic ID of the lottery
   * @param {number} opts.instanceNumber - Winner instance the report belongs to
   */
  openErhaltungsberichtComposer({
    categoryId,
    title,
    template,
    packetPostId,
    packetTopicId,
    instanceNumber,
  }) {
    this.composer.open({
      action: Composer.CREATE_TOPIC,
      categoryId,
      title,
      reply: template || "",
      draftKey: `new_topic_erhaltungsbericht_${packetPostId}_${instanceNumber}_${Date.now()}`,
      packet_post_id: packetPostId,
      packet_topic_id: packetTopicId,
      winner_instance_number: instanceNumber,
      skipSimilarTopics: true,
    });
  }

  /**
   * Format a date string for display
   *
   * @param {string} dateStr - ISO date string
   * @returns {string|null} formatted date or null
   */
  formatCollectedDate(dateStr) {
    if (!dateStr) {
      return null;
    }
    const date = new Date(dateStr);
    const locale = I18n.locale || "en";
    return date.toLocaleDateString(locale, {
      year: "numeric",
      month: "2-digit",
      day: "2-digit",
    });
  }
}
