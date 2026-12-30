import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { hash } from "@ember/helper";
import { on } from "@ember/modifier";
import { action } from "@ember/object";
import DButton from "discourse/components/d-button";
import DModal from "discourse/components/d-modal";
import { ajax } from "discourse/lib/ajax";
import { popupAjaxError } from "discourse/lib/ajax-error";
import EmailGroupUserChooser from "discourse/select-kit/components/email-group-user-chooser";
import { not } from "discourse/truth-helpers";
import { i18n } from "discourse-i18n";

/**
 * Modal component for passing a won packet on to another member.
 * Closes with the API response after a successful transfer.
 *
 * @component TransferPacketModal
 * @param {number} model.postId - Post ID of the packet
 * @param {number} model.instanceNumber - Instance number of the winner entry
 * @param {string} model.winnerUsername - Current winner's username
 * @param {string} model.packetTitle - Packet title
 */
export default class TransferPacketModal extends Component {
  @tracked recipient = [];
  @tracked reason = "";
  @tracked submitting = false;

  /**
   * @returns {boolean}
   */
  get canSubmit() {
    return (
      !this.submitting &&
      this.recipient.length === 1 &&
      this.reason.trim().length > 0
    );
  }

  @action
  updateRecipient(usernames) {
    this.recipient = usernames;
  }

  @action
  updateReason(event) {
    this.reason = event.target.value;
  }

  @action
  async submit() {
    if (!this.canSubmit) {
      return;
    }

    this.submitting = true;
    try {
      const result = await ajax(
        `/vzekc-verlosung/packets/${this.args.model.postId}/transfer`,
        {
          type: "POST",
          data: {
            instance_number: this.args.model.instanceNumber,
            username: this.recipient[0],
            reason: this.reason.trim(),
          },
        }
      );
      this.args.closeModal(result);
    } catch (error) {
      popupAjaxError(error);
    } finally {
      this.submitting = false;
    }
  }

  <template>
    <DModal
      @title={{i18n "vzekc_verlosung.transfer.title"}}
      @closeModal={{@closeModal}}
      class="transfer-packet-modal"
    >
      <:body>
        <p>{{i18n
            "vzekc_verlosung.transfer.description"
            winner=@model.winnerUsername
            packet=@model.packetTitle
          }}</p>
        <div class="control-group">
          <label>{{i18n "vzekc_verlosung.transfer.recipient_label"}}</label>
          <EmailGroupUserChooser
            @value={{this.recipient}}
            @onChange={{this.updateRecipient}}
            @options={{hash
              maximum=1
              excludeCurrentUser=false
              includeGroups=false
            }}
            class="transfer-recipient-chooser"
          />
        </div>
        <div class="control-group">
          <label for="transfer-reason">{{i18n
              "vzekc_verlosung.transfer.reason_label"
            }}</label>
          <textarea
            {{on "input" this.updateReason}}
            id="transfer-reason"
            class="transfer-reason-input"
            rows="4"
            maxlength="1000"
          >{{this.reason}}</textarea>
          <div class="transfer-reason-help">{{i18n
              "vzekc_verlosung.transfer.reason_help"
            }}</div>
        </div>
      </:body>
      <:footer>
        <DButton
          @action={{this.submit}}
          @label="vzekc_verlosung.transfer.transfer"
          @icon="right-left"
          @disabled={{not this.canSubmit}}
          class="btn-primary"
        />
      </:footer>
    </DModal>
  </template>
}
