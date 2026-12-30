import { getOwner } from "@ember/owner";
import { click, fillIn, render, settled } from "@ember/test-helpers";
import { module, test } from "qunit";
import ModalContainer from "discourse/components/modal-container";
import { setupRenderingTest } from "discourse/tests/helpers/component-test";
import pretender, {
  parsePostData,
  response,
} from "discourse/tests/helpers/create-pretender";

module(
  "Integration | Service | packet-fulfillment | mark as shipped",
  function (hooks) {
    setupRenderingTest(hooks);

    hooks.beforeEach(async function () {
      this.requests = [];
      this.completions = [];
      pretender.post("/vzekc-verlosung/packets/42/mark-shipped", (request) => {
        this.requests.push(parsePostData(request.requestBody));
        return response({ winners: [{ instance_number: 1 }] });
      });

      await render(<template><ModalContainer /></template>);
      getOwner(this)
        .lookup("service:packet-fulfillment")
        .markEntryAsShipped(
          42,
          { username: "winner", instance_number: 1 },
          {
            packetTitle: "Printer",
            onComplete: (result) => this.completions.push(result),
          }
        );
      await settled();
    });

    test("closing the modal with the x completes without a result", async function (assert) {
      await click(".mark-shipped-modal .modal-close");

      assert.deepEqual(this.completions, [null]);
      assert.deepEqual(this.requests, []);
    });

    test("confirming completes once with the updated winners", async function (assert) {
      await fillIn(".mark-shipped-modal .tracking-info-input", "DHL 123");
      await click(".mark-shipped-modal .btn-primary");

      assert.deepEqual(this.completions, [
        { winners: [{ instance_number: 1 }] },
      ]);
      assert.deepEqual(this.requests, [
        { instance_number: "1", tracking_info: "DHL 123" },
      ]);
    });
  }
);
