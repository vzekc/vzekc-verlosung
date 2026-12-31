import icon from "discourse/helpers/d-icon";
import { i18n } from "discourse-i18n";

/**
 * Link to the lottery in which the winner raffles a packet off again
 *
 * @component RelotteryLink
 * @param {string} url - URL of the new lottery; renders nothing when empty
 */
const RelotteryLink = <template>
  {{#if @url}}
    <a href={{@url}} class="relottery-link">
      {{icon "ticket"}}
      {{i18n "vzekc_verlosung.relottery.link"}}
    </a>
  {{/if}}
</template>;

export default RelotteryLink;
