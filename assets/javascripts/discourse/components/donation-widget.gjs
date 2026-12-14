import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { concat, fn } from "@ember/helper";
import { action } from "@ember/object";
import { service } from "@ember/service";
import DButton from "discourse/components/d-button";
import avatar from "discourse/helpers/avatar";
import icon from "discourse/helpers/d-icon";
import formatUsername from "discourse/helpers/format-username";
import { ajax } from "discourse/lib/ajax";
import { popupAjaxError } from "discourse/lib/ajax-error";
import { bind } from "discourse/lib/decorators";
import Composer from "discourse/models/composer";
import { eq, gt } from "discourse/truth-helpers";
import { i18n } from "discourse-i18n";
import LocationMapLink from "./location-map-link";
import AssignOfferModal from "./modal/assign-offer-modal";
import OnsiteLotteryModal from "./modal/onsite-lottery-modal";
import OfferDistance from "./offer-distance";
import PickupStats from "./pickup-stats";

/**
 * Donation widget component for managing pickup offers
 *
 * @component DonationWidget
 * Shows donation state, pickup offers from pickers, and action buttons for facilitator
 *
 * Roles:
 * - facilitator: User who created donation, manages offers, provides donor contact
 * - picker: User who offers to pick up donation
 *
 * @param {Object} args.data.post - The post object (passed via renderGlimmer)
 */
export default class DonationWidget extends Component {
  @service currentUser;
  @service appEvents;
  @service composer;
  @service dialog;
  @service modal;
  @service router;
  @service siteSettings;

  @tracked donationData = null;
  @tracked pickupOffers = [];
  @tracked userOffer = null;
  @tracked lotteryInterests = [];
  @tracked userInterest = null;
  @tracked loading = true;
  @tracked actionInProgress = false;

  constructor() {
    super(...arguments);
    if (this.shouldShow) {
      this.loadDonationData();
      this.appEvents.on("donation:data-changed", this, this.onDataChanged);
      document.addEventListener("visibilitychange", this.onVisibilityChange);
    } else {
      this.loading = false;
    }
  }

  willDestroy() {
    super.willDestroy(...arguments);
    if (this.shouldShow) {
      this.appEvents.off("donation:data-changed", this, this.onDataChanged);
      document.removeEventListener("visibilitychange", this.onVisibilityChange);
    }
  }

  @bind
  onVisibilityChange() {
    if (!document.hidden && this.shouldShow) {
      this.loadDonationData();
    }
  }

  /**
   * Get the post object from component args
   *
   * @type {Object}
   */
  get post() {
    return this.args.data?.post;
  }

  @bind
  onDataChanged(postId) {
    if (postId === this.post?.id) {
      this.loadDonationData();
    }
  }

  /**
   * Load donation data including offers
   */
  async loadDonationData() {
    this.loading = true;
    try {
      const initialData = this.post?.donation_data;
      if (!initialData) {
        return;
      }

      // Fetch fresh donation data from backend to get current state
      const donationResult = await ajax(
        `/vzekc-verlosung/donations/${initialData.id}`
      );
      this.donationData = donationResult.donation;

      // Load pickup offers and lottery interests (except for drafts)
      if (this.donationData.state !== "draft") {
        const offersResult = await ajax(
          `/vzekc-verlosung/donations/${this.donationData.id}/pickup-offers`
        );
        this.pickupOffers = offersResult.offers || [];

        // Find user's offer if any
        this.userOffer = this.pickupOffers.find(
          (offer) =>
            offer.user.id === this.currentUser.id &&
            (offer.state === "pending" || offer.state === "assigned")
        );

        const interestsResult = await ajax(
          `/vzekc-verlosung/donations/${this.donationData.id}/lottery-interests`
        );
        this.lotteryInterests = interestsResult.interests || [];

        // Find user's interest if any
        this.userInterest = this.lotteryInterests.find(
          (interest) => interest.user.id === this.currentUser.id
        );
      }
    } catch (error) {
      popupAjaxError(error);
    } finally {
      this.loading = false;
    }
  }

  /**
   * Usernames of the pickup offerers, shown on the member map
   *
   * @returns {Array<string>}
   */
  get offerUsernames() {
    return this.pickupOffers.map((offer) => offer.user.username);
  }

  /**
   * Check if this widget should be shown
   *
   * @type {boolean}
   */
  get shouldShow() {
    return this.currentUser && this.post?.is_donation_post;
  }

  /**
   * Check if user is the donation facilitator
   *
   * @type {boolean}
   */
  get isFacilitator() {
    return (
      this.donationData &&
      this.currentUser.id === this.donationData.creator_user_id
    );
  }

  // Backwards compatibility alias
  get isCreator() {
    return this.isFacilitator;
  }

  /**
   * Check if user can offer to pick up
   *
   * @type {boolean}
   */
  get canOfferPickup() {
    return this.donationData?.state === "open" && !this.userOffer;
  }

  /**
   * Check if user can retract their offer
   * Only possible when donation is still open and offer is pending
   *
   * @type {boolean}
   */
  get canRetractOffer() {
    return (
      this.donationData?.state === "open" &&
      this.userOffer &&
      this.userOffer.state === "pending"
    );
  }

  /**
   * Check if donation is assigned to current user
   *
   * @type {boolean}
   */
  get isAssignedToUser() {
    return (
      this.userOffer &&
      this.userOffer.state === "assigned" &&
      this.donationData?.state === "assigned"
    );
  }

  /**
   * Get the assigned or picked_up offer
   *
   * @type {Object|null}
   */
  get assignedOffer() {
    return this.pickupOffers.find(
      (offer) => offer.state === "assigned" || offer.state === "picked_up"
    );
  }

  /**
   * Whether the facilitator can auto-assign the donation
   * (open state with at least one pending offer)
   *
   * @type {boolean}
   */
  get canAutoAssign() {
    return (
      this.isFacilitator &&
      this.donationData?.state === "open" &&
      this.pickupOffers.some((offer) => offer.state === "pending")
    );
  }

  /**
   * Get other (pending) offers
   *
   * @type {Array}
   */
  get otherOffers() {
    return this.pickupOffers.filter((offer) => offer.state === "pending");
  }

  /**
   * Format the assigned_at date as "Zugewiesen am <datum>"
   *
   * @type {string}
   */
  get formattedAssignedAt() {
    const assignedAt = this.assignedOffer?.assigned_at;
    if (!assignedAt) {
      return i18n("vzekc_verlosung.donation.state.assigned");
    }

    const date = new Date(assignedAt);
    const dateStr = date.toLocaleDateString("de-DE", {
      day: "numeric",
      month: "short",
      year: "numeric",
    });

    return i18n("vzekc_verlosung.donation.assigned_at_date", {
      date: dateStr,
    });
  }

  /**
   * Check if donation is in a finalized state (assigned, picked_up, or closed)
   *
   * @type {boolean}
   */
  get isFinalizedState() {
    return ["assigned", "picked_up", "closed"].includes(
      this.donationData?.state
    );
  }

  /**
   * Key of the displayed state; a closed donation nobody picked up has its own
   *
   * @type {string}
   */
  get stateLabel() {
    const state = this.donationData.state;
    return state === "closed" && !this.assignedOffer
      ? "closed_without_pickup"
      : state;
  }

  /**
   * Check if the user can close the donation without a picker
   *
   * @type {boolean}
   */
  get canClose() {
    return this.isFacilitator && this.donationData.state === "open";
  }

  /**
   * Check if lottery was created from this donation
   *
   * @type {boolean}
   */
  get hasLotteryCreated() {
    return this.donationData?.lottery_id != null;
  }

  /**
   * Check if Erhaltungsbericht was written for this donation
   *
   * @type {boolean}
   */
  get hasErhaltungsberichtCreated() {
    return this.donationData?.erhaltungsbericht?.id != null;
  }

  /**
   * Check if donation is assigned to an onsite lottery event
   *
   * @type {boolean}
   */
  get hasOnsiteLottery() {
    return this.donationData?.onsite_lottery_event != null;
  }

  /**
   * Check if current user picked up the donation and needs to take action
   *
   * @type {boolean}
   */
  get needsPickupAction() {
    if (!this.donationData || !this.currentUser) {
      return false;
    }

    // Check if donation is in picked_up or closed state
    if (!["picked_up", "closed"].includes(this.donationData.state)) {
      return false;
    }

    // Don't show next steps if lottery already created
    if (this.hasLotteryCreated) {
      return false;
    }

    // Don't show next steps if Erhaltungsbericht already written
    if (this.hasErhaltungsberichtCreated) {
      return false;
    }

    // Don't show next steps if assigned to onsite lottery
    if (this.hasOnsiteLottery) {
      return false;
    }

    // Check if current user is the one who picked it up
    const pickedUpOffer = this.pickupOffers.find(
      (offer) => offer.state === "picked_up"
    );

    return pickedUpOffer && pickedUpOffer.user.id === this.currentUser.id;
  }

  /**
   * Check if user can express lottery interest
   *
   * @type {boolean}
   */
  get canExpressInterest() {
    return this.donationData?.state === "open" && !this.userInterest;
  }

  /**
   * Check if user can retract their lottery interest
   *
   * @type {boolean}
   */
  get canRetractInterest() {
    return this.donationData?.state === "open" && this.userInterest;
  }

  /**
   * Offer to pick up this donation
   */
  @action
  async offerPickup() {
    if (this.actionInProgress) {
      return;
    }

    this.actionInProgress = true;

    try {
      await ajax(
        `/vzekc-verlosung/donations/${this.donationData.id}/pickup-offers`,
        {
          type: "POST",
        }
      );

      this.appEvents.trigger("donation:data-changed", this.post.id);
    } catch (error) {
      popupAjaxError(error);
    } finally {
      this.actionInProgress = false;
    }
  }

  /**
   * Retract pickup offer
   */
  @action
  async retractOffer() {
    if (this.actionInProgress || !this.userOffer) {
      return;
    }

    this.actionInProgress = true;

    try {
      await ajax(`/vzekc-verlosung/pickup-offers/${this.userOffer.id}`, {
        type: "DELETE",
      });

      this.appEvents.trigger("donation:data-changed", this.post.id);
    } catch (error) {
      popupAjaxError(error);
    } finally {
      this.actionInProgress = false;
    }
  }

  /**
   * Assign donation to a specific picker
   * Opens modal for facilitator to provide donor's contact information
   *
   * @param {Object} offer - The pickup offer from the picker to assign
   */
  @action
  assignOffer(offer) {
    const pending = this.pickupOffers.filter((o) => o.state === "pending");
    const balanceOf = (o) => o.user.pickup_stats?.balance || 0;
    const balances = pending.map(balanceOf);
    const min = balances.length ? Math.min(...balances) : 0;
    const requireExplanation = pending.length > 1 && balanceOf(offer) > min;
    const systemChoice = pending
      .filter((o) => balanceOf(o) === min)
      .map((o) => o.user.username);

    this.modal.show(AssignOfferModal, {
      model: {
        offer,
        donationId: this.donationData.id,
        donorContact: this.donationData.donor_contact,
        requireExplanation,
        systemChoice,
        onAssigned: () => {
          this.appEvents.trigger("donation:data-changed", this.post.id);
        },
      },
    });
  }

  /**
   * Auto-assign the donation to the picker with the lowest pickup balance.
   * Opens the assignment modal in automatic mode; the server selects the
   * recipient when the contact-info form is submitted.
   */
  @action
  autoAssign() {
    this.modal.show(AssignOfferModal, {
      model: {
        auto: true,
        donationId: this.donationData.id,
        donorContact: this.donationData.donor_contact,
        onAssigned: () => {
          this.appEvents.trigger("donation:data-changed", this.post.id);
        },
      },
    });
  }

  /**
   * Close the donation because no picker was found, after confirmation
   */
  @action
  async closeWithoutPickup() {
    if (this.actionInProgress) {
      return;
    }

    const confirmed = await this.dialog.confirm({
      title: i18n("vzekc_verlosung.donation.close_confirm.title"),
      message: i18n("vzekc_verlosung.donation.close_confirm.message"),
    });
    if (!confirmed) {
      return;
    }

    this.actionInProgress = true;

    try {
      await ajax(`/vzekc-verlosung/donations/${this.donationData.id}/close`, {
        type: "PUT",
      });

      this.appEvents.trigger("donation:data-changed", this.post.id);
    } catch (error) {
      popupAjaxError(error);
    } finally {
      this.actionInProgress = false;
    }
  }

  /**
   * Mark donation as picked up
   */
  @action
  async markPickedUp() {
    if (this.actionInProgress || !this.userOffer) {
      return;
    }

    this.actionInProgress = true;

    try {
      await ajax(
        `/vzekc-verlosung/pickup-offers/${this.userOffer.id}/mark-picked-up`,
        {
          type: "PUT",
        }
      );

      this.appEvents.trigger("donation:data-changed", this.post.id);
    } catch (error) {
      popupAjaxError(error);
    } finally {
      this.actionInProgress = false;
    }
  }

  /**
   * Open composer to write Erhaltungsbericht
   * The erhaltungsbericht_donation_id is passed to the composer and will be stored
   * as a custom field when the topic is created, allowing for a link back to the donation
   */
  @action
  writeErhaltungsbericht() {
    const erhaltungsberichtCategoryId = parseInt(
      this.siteSettings.vzekc_verlosung_erhaltungsberichte_category_id,
      10
    );

    if (!erhaltungsberichtCategoryId) {
      this.appEvents.trigger(
        "modal-body:flash",
        "error",
        "vzekc_verlosung.erhaltungsbericht.category_not_configured"
      );
      return;
    }

    const template =
      this.siteSettings.vzekc_verlosung_erhaltungsbericht_template || "";
    const topic = this.post.topic;

    // Open composer with erhaltungsbericht_donation_id for linking
    // The topic_created hook will store the donation_id as a custom field
    this.composer.open({
      action: Composer.CREATE_TOPIC,
      categoryId: erhaltungsberichtCategoryId,
      title: topic.title,
      reply: template,
      draftKey: `erhaltungsbericht_donation_${this.donationData.id}_${Date.now()}`,
      erhaltungsbericht_donation_id: this.donationData.id,
      skipSimilarTopics: true,
    });
  }

  /**
   * Navigate to lottery creation page with donation data
   */
  @action
  createLottery() {
    if (!this.siteSettings.vzekc_verlosung_enabled) {
      return;
    }

    const topic = this.post.topic;

    this.router.transitionTo("newLottery", {
      queryParams: {
        donation_id: this.donationData.id,
        donation_title: topic.title,
      },
    });
  }

  /**
   * Open modal to assign donation to onsite lottery event
   */
  @action
  assignOnsiteLottery() {
    this.modal.show(OnsiteLotteryModal, {
      model: {
        donationId: this.donationData.id,
        onAssigned: () => {
          this.appEvents.trigger("donation:data-changed", this.post.id);
        },
      },
    });
  }

  /**
   * Express lottery interest
   */
  @action
  async expressInterest() {
    if (this.actionInProgress) {
      return;
    }

    this.actionInProgress = true;

    try {
      await ajax(
        `/vzekc-verlosung/donations/${this.donationData.id}/lottery-interests`,
        {
          type: "POST",
        }
      );

      this.appEvents.trigger("donation:data-changed", this.post.id);
    } catch (error) {
      popupAjaxError(error);
    } finally {
      this.actionInProgress = false;
    }
  }

  /**
   * Retract lottery interest
   */
  @action
  async retractInterest() {
    if (this.actionInProgress || !this.userInterest) {
      return;
    }

    this.actionInProgress = true;

    try {
      await ajax(`/vzekc-verlosung/lottery-interests/${this.userInterest.id}`, {
        type: "DELETE",
      });

      this.appEvents.trigger("donation:data-changed", this.post.id);
    } catch (error) {
      popupAjaxError(error);
    } finally {
      this.actionInProgress = false;
    }
  }

  <template>
    {{#if this.shouldShow}}
      <div class="donation-widget">
        {{#if this.loading}}
          <div class="donation-widget-loading">
            {{icon "spinner"}}
            {{i18n "vzekc_verlosung.ticket.loading"}}
          </div>
        {{else}}
          <div class="donation-header">
            <div class="donation-id">
              <strong>{{i18n
                  "vzekc_verlosung.donation.donation_number"
                }}:</strong>
              {{this.donationData.id}}
            </div>
            <div class="donation-state">
              <strong>{{i18n "vzekc_verlosung.donation.state.title"}}:</strong>
              {{i18n
                (concat "vzekc_verlosung.donation.state." this.stateLabel)
              }}
            </div>
            {{#if this.donationData.postcode}}
              <div class="donation-location">
                <LocationMapLink
                  @postcode={{this.donationData.postcode}}
                  @label={{this.post.topic.title}}
                  @coordinates={{this.donationData.coordinates}}
                  @usernames={{this.offerUsernames}}
                />
              </div>
            {{/if}}
          </div>

          {{! Restructured view for assigned/picked_up/closed states }}
          {{#if this.isFinalizedState}}
            {{#if this.assignedOffer}}
              <div class="assigned-offer-section">
                <h4>{{i18n "vzekc_verlosung.donation.assigned_to"}}</h4>
                <div class="assigned-offer-item">
                  <a
                    class="trigger-user-card offer-user-info"
                    data-user-card={{this.assignedOffer.user.username}}
                    title={{this.assignedOffer.user.username}}
                  >
                    <span class="offer-avatar">
                      {{avatar this.assignedOffer.user imageSize="medium"}}
                      <PickupStats
                        @stats={{this.assignedOffer.user.pickup_stats}}
                      />
                    </span>
                    <span class="offer-username">
                      {{formatUsername this.assignedOffer.user.username}}
                    </span>
                  </a>
                  <OfferDistance
                    @offer={{this.assignedOffer}}
                    @offers={{this.pickupOffers}}
                    @place={{this.donationData.postcode}}
                    @label={{this.post.topic.title}}
                    @coordinates={{this.donationData.coordinates}}
                  />
                  {{! Only show "Zugewiesen am <datum>" badge when donation is in assigned state }}
                  {{#if (eq this.donationData.state "assigned")}}
                    <span class="offer-state-badge assigned">
                      ({{this.formattedAssignedAt}})
                    </span>
                  {{/if}}
                </div>
              </div>
            {{/if}}

            {{#if (gt this.otherOffers.length 0)}}
              <div class="other-offers-section">
                <h4>{{i18n "vzekc_verlosung.donation.other_offers"}}</h4>
                {{#each this.otherOffers as |offer|}}
                  <div class="other-offer-item">
                    <a
                      class="trigger-user-card offer-user-info"
                      data-user-card={{offer.user.username}}
                      title={{offer.user.username}}
                    >
                      <span class="offer-avatar">
                        {{avatar offer.user imageSize="medium"}}
                        <PickupStats @stats={{offer.user.pickup_stats}} />
                      </span>
                      <span class="offer-username">
                        {{formatUsername offer.user.username}}
                      </span>
                    </a>
                    <OfferDistance
                      @offer={{offer}}
                      @offers={{this.pickupOffers}}
                      @place={{this.donationData.postcode}}
                      @label={{this.post.topic.title}}
                      @coordinates={{this.donationData.coordinates}}
                    />
                  </div>
                {{/each}}
              </div>
            {{/if}}
          {{else}}
            {{! Standard view for open/draft states }}
            {{#if (gt this.pickupOffers.length 0)}}
              <div class="pickup-offers-list">
                <h4>{{i18n "vzekc_verlosung.donation.pickup_offers"}}</h4>
                <p class="pickup-balance-rule">
                  {{i18n "vzekc_verlosung.donation.pickup_balance_rule"}}
                </p>
                {{#each this.pickupOffers as |offer|}}
                  <div class="pickup-offer-item">
                    <div class="offer-user-line">
                      <a
                        class="trigger-user-card offer-user-info"
                        data-user-card={{offer.user.username}}
                        title={{offer.user.username}}
                      >
                        <span class="offer-avatar">
                          {{avatar offer.user imageSize="medium"}}
                          <PickupStats @stats={{offer.user.pickup_stats}} />
                        </span>
                        <span class="offer-username">
                          {{formatUsername offer.user.username}}
                        </span>
                      </a>
                      <OfferDistance
                        @offer={{offer}}
                        @offers={{this.pickupOffers}}
                        @place={{this.donationData.postcode}}
                        @label={{this.post.topic.title}}
                        @coordinates={{this.donationData.coordinates}}
                      />
                      {{#if (eq offer.state "assigned")}}
                        <span class="offer-state-badge assigned">
                          ({{i18n "vzekc_verlosung.donation.state.assigned"}})
                        </span>
                      {{/if}}
                      {{#if (eq offer.state "picked_up")}}
                        <span class="offer-state-badge picked-up">
                          ({{i18n "vzekc_verlosung.donation.state.picked_up"}})
                        </span>
                      {{/if}}
                    </div>
                    {{#if this.isCreator}}
                      {{#if (eq this.donationData.state "open")}}
                        <DButton
                          @action={{fn this.assignOffer offer}}
                          @label="vzekc_verlosung.donation.assign"
                          @icon="user-plus"
                          @disabled={{this.actionInProgress}}
                          class="btn-small assign-offer-button"
                        />
                      {{/if}}
                    {{/if}}
                  </div>
                {{/each}}
                {{#if this.canAutoAssign}}
                  <div class="pickup-offers-actions">
                    <DButton
                      @action={{this.autoAssign}}
                      @label="vzekc_verlosung.donation.auto_assign"
                      @icon="dice"
                      @disabled={{this.actionInProgress}}
                      class="btn-small auto-assign-button"
                    />
                  </div>
                {{/if}}
              </div>
            {{else}}
              <div class="no-offers">
                {{i18n "vzekc_verlosung.donation.no_offers"}}
              </div>
            {{/if}}
          {{/if}}

          {{! Offer pickup button - shown below the list }}
          {{#if this.canOfferPickup}}
            <div class="donation-actions">
              <DButton
                @action={{this.offerPickup}}
                @label="vzekc_verlosung.donation.offer_pickup"
                @icon="hand-point-up"
                @disabled={{this.actionInProgress}}
                class="btn-primary offer-pickup-button"
              />
            </div>
          {{/if}}

          {{#if this.canRetractOffer}}
            <div class="donation-user-offer">
              <div class="user-offer-notice">
                {{icon "check"}}
                {{i18n "vzekc_verlosung.donation.your_offer"}}
              </div>
              <DButton
                @action={{this.retractOffer}}
                @label="vzekc_verlosung.donation.retract_offer"
                @icon="arrow-rotate-left"
                @disabled={{this.actionInProgress}}
                class="btn-danger retract-offer-button"
              />
            </div>
          {{/if}}

          {{! Lottery interest list }}
          {{#if (gt this.lotteryInterests.length 0)}}
            <div class="lottery-interests-list">
              <h4>{{i18n "vzekc_verlosung.donation.lottery_interests"}}</h4>
              {{#each this.lotteryInterests as |interest|}}
                <div class="lottery-interest-item">
                  <a
                    class="trigger-user-card offer-user-info"
                    data-user-card={{interest.user.username}}
                    title={{interest.user.username}}
                  >
                    {{avatar interest.user imageSize="medium"}}
                    <span class="offer-username">
                      {{formatUsername interest.user.username}}
                    </span>
                  </a>
                </div>
              {{/each}}
            </div>
          {{/if}}

          {{! Express interest button }}
          {{#if this.canExpressInterest}}
            <div class="donation-actions">
              <DButton
                @action={{this.expressInterest}}
                @label="vzekc_verlosung.donation.express_interest"
                @icon="hand-holding-heart"
                @disabled={{this.actionInProgress}}
                class="btn-primary express-interest-button"
              />
            </div>
          {{/if}}

          {{#if this.canRetractInterest}}
            <div class="donation-user-interest">
              <div class="user-interest-notice">
                {{icon "check"}}
                {{i18n "vzekc_verlosung.donation.your_interest"}}
              </div>
              <DButton
                @action={{this.retractInterest}}
                @label="vzekc_verlosung.donation.retract_interest"
                @icon="arrow-rotate-left"
                @disabled={{this.actionInProgress}}
                class="btn-danger retract-interest-button"
              />
            </div>
          {{/if}}

          {{#if this.canClose}}
            <div class="donation-actions">
              <DButton
                @action={{this.closeWithoutPickup}}
                @label="vzekc_verlosung.donation.close_without_pickup"
                @icon="xmark"
                @disabled={{this.actionInProgress}}
                class="btn-default close-donation-button"
              />
            </div>
          {{/if}}

          {{#if this.isAssignedToUser}}
            <div class="donation-assigned-to-user">
              <div class="assigned-notice">
                {{icon "circle-check"}}
                {{i18n "vzekc_verlosung.donation.assigned_to_you"}}
              </div>
              <DButton
                @action={{this.markPickedUp}}
                @label="vzekc_verlosung.donation.mark_picked_up"
                @icon="check"
                @disabled={{this.actionInProgress}}
                class="btn-primary mark-picked-up-button"
              />
            </div>
          {{/if}}

          {{#if this.hasLotteryCreated}}
            <div class="donation-lottery-created">
              <h4>{{i18n "vzekc_verlosung.donation.lottery_created"}}</h4>
              <p>{{i18n
                  "vzekc_verlosung.donation.lottery_created_description"
                }}</p>
              <a
                href={{this.donationData.lottery.url}}
                class="btn btn-primary lottery-link-button"
              >
                {{icon "gift"}}
                {{i18n "vzekc_verlosung.donation.view_lottery"}}
              </a>
            </div>
          {{else if this.hasErhaltungsberichtCreated}}
            <div class="donation-erhaltungsbericht-link">
              {{icon "file-lines"}}
              <a href={{this.donationData.erhaltungsbericht.url}}>
                {{i18n "vzekc_verlosung.donation.view_erhaltungsbericht"}}
              </a>
            </div>
          {{else if this.hasOnsiteLottery}}
            <div class="donation-onsite-lottery-assigned">
              {{icon "calendar-check"}}
              <span>{{i18n
                  "vzekc_verlosung.donation.onsite_lottery_assigned"
                  event_name=this.donationData.onsite_lottery_event.name
                }}</span>
            </div>
          {{else if this.needsPickupAction}}
            <div class="donation-next-steps">
              <h4>{{i18n "vzekc_verlosung.donation.next_steps"}}</h4>
              <p>{{i18n "vzekc_verlosung.donation.next_steps_description"}}</p>
              <div class="next-steps-buttons">
                <DButton
                  @action={{this.writeErhaltungsbericht}}
                  @label="vzekc_verlosung.donation.write_erhaltungsbericht"
                  @icon="pen"
                  class="btn-primary write-erhaltungsbericht-button"
                />
                <DButton
                  @action={{this.createLottery}}
                  @label="vzekc_verlosung.donation.create_lottery_action"
                  @icon="gift"
                  class="btn-primary create-lottery-button"
                />
                <DButton
                  @action={{this.assignOnsiteLottery}}
                  @label="vzekc_verlosung.donation.assign_onsite_lottery"
                  @icon="calendar-plus"
                  class="btn-primary assign-onsite-lottery-button"
                />
              </div>
            </div>
          {{/if}}
        {{/if}}
      </div>
    {{/if}}
  </template>
}
