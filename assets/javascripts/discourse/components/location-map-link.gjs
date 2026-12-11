import Component from "@glimmer/component";
import { service } from "@ember/service";
import icon from "discourse/helpers/d-icon";
import { i18n } from "discourse-i18n";
import memberMapUrl from "../lib/member-map-url";

/**
 * Displays a location/postcode linking to the member map, which shows the
 * place together with the viewer's home location and the distance between them
 *
 * @component LocationMapLink
 * @param {string} postcode - The postcode/place to display and show on the map
 * @param {string} [label] - Name of what is located there, e.g. the donation title
 * @param {{lat: number, lng: number}} [coordinates] - Position of the place, when known
 * @param {Array<string>} [usernames] - Members to show with their distance, e.g. the pickup offerers
 */
export default class LocationMapLink extends Component {
  @service siteSettings;

  /**
   * Member map URL centered on the location
   * @returns {string|null} null when the member map plugin is disabled
   */
  get memberMapUrl() {
    if (!this.siteSettings.vzekc_map_enabled) {
      return null;
    }
    return memberMapUrl({
      place: this.args.postcode,
      label: this.args.label,
      coordinates: this.args.coordinates,
      usernames: this.args.usernames,
    });
  }

  <template>
    <div class="location-map-link">
      {{#if this.memberMapUrl}}
        <a
          href={{this.memberMapUrl}}
          class="location-trigger"
          title={{i18n "vzekc_verlosung.location_map_link.title"}}
        >
          {{icon "location-dot"}}
          <span class="postcode-value">{{@postcode}}</span>
        </a>
      {{else}}
        <span class="location-trigger">
          {{icon "location-dot"}}
          <span class="postcode-value">{{@postcode}}</span>
        </span>
      {{/if}}
    </div>
  </template>
}
