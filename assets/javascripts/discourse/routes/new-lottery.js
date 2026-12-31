import { service } from "@ember/service";
import { ajax } from "discourse/lib/ajax";
import { popupAjaxError } from "discourse/lib/ajax-error";
import DiscourseRoute from "discourse/routes/discourse";

/**
 * Route for creating new lottery topics
 * Accessible at /new-lottery
 *
 * Query params:
 * - donation_id: ID of donation to link lottery to
 * - donation_title: Title from donation to pre-fill
 * - relottery_post_id: Post ID of a won packet to raffle off again
 */
export default class NewLotteryRoute extends DiscourseRoute {
  @service router;
  @service siteSettings;

  queryParams = {
    donation_id: { refreshModel: false },
    donation_title: { refreshModel: false },
    relottery_post_id: { refreshModel: false },
  };

  beforeModel() {
    // Redirect to login if not authenticated
    if (!this.currentUser) {
      this.replaceWith("login");
      return;
    }

    // Check if lottery feature is enabled
    if (!this.siteSettings.vzekc_verlosung_enabled) {
      this.replaceWith("discovery.latest");
      return;
    }

    // Get lottery category ID
    const lotteryCategoryId = parseInt(
      this.siteSettings.vzekc_verlosung_category_id,
      10
    );

    if (!lotteryCategoryId) {
      this.replaceWith("discovery.latest");
      return;
    }
  }

  async model(params) {
    let relotterySource = null;
    if (params.relottery_post_id) {
      try {
        relotterySource = await ajax(
          `/vzekc-verlosung/packets/${params.relottery_post_id}/relottery-draft`
        );
      } catch (error) {
        popupAjaxError(error);
        this.router.replaceWith("activeLotteries");
        return;
      }
    }

    return {
      relotterySource,
      donationId: params.donation_id ? parseInt(params.donation_id, 10) : null,
      donationTitle: params.donation_title || null,
    };
  }
}
