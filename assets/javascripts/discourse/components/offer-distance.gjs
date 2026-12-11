import Component from "@glimmer/component";
import { service } from "@ember/service";
import icon from "discourse/helpers/d-icon";
import { i18n } from "discourse-i18n";
import memberMapUrl from "../lib/member-map-url";

/**
 * Straight-line distance from a pickup offerer's home location to the
 * donation, linking to the member map that shows all offerers around the
 * donation. Renders nothing when the distance is unknown.
 *
 * @component OfferDistance
 * @param {Object} offer - Pickup offer with distance_km
 * @param {Array<Object>} offers - All offers shown alongside, for the map
 * @param {string} place - The donation's postcode/place
 * @param {string} [label] - The donation title
 * @param {{lat: number, lng: number}} [coordinates] - Position of the donation, when known
 */
export default class OfferDistance extends Component {
  @service siteSettings;

  /**
   * Formatted distance, e.g. "17 km"
   * @returns {string|null}
   */
  get distance() {
    const km = this.args.offer.distance_km;
    if (km === null || km === undefined) {
      return null;
    }
    return i18n("vzekc_verlosung.donation.offer_distance", {
      distance: km.toLocaleString(undefined, {
        maximumFractionDigits: km < 10 ? 1 : 0,
      }),
    });
  }

  /**
   * Member map URL showing all offerers and the donation
   * @returns {string|null} null when the member map plugin is disabled
   */
  get mapUrl() {
    if (!this.siteSettings.vzekc_map_enabled) {
      return null;
    }
    return memberMapUrl({
      place: this.args.place,
      label: this.args.label,
      coordinates: this.args.coordinates,
      usernames: this.args.offers.map((offer) => offer.user.username),
    });
  }

  <template>
    {{#if this.distance}}
      {{#if this.mapUrl}}
        <a
          href={{this.mapUrl}}
          class="offer-distance"
          title={{i18n "vzekc_verlosung.donation.offer_distance_title"}}
        >
          {{icon "location-dot"}}
          {{this.distance}}
        </a>
      {{else}}
        <span class="offer-distance">
          {{icon "location-dot"}}
          {{this.distance}}
        </span>
      {{/if}}
    {{/if}}
  </template>
}
